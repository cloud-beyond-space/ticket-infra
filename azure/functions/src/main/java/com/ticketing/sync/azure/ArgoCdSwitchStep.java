package com.ticketing.sync.azure;

import com.azure.json.JsonProviders;
import com.azure.json.JsonReader;
import com.ticketing.sync.Env;
import com.ticketing.sync.failover.FailoverRunner;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.security.cert.CertificateFactory;
import java.time.Duration;
import java.util.Base64;
import java.util.Map;
import java.util.function.Function;
import java.util.logging.Logger;
import javax.net.ssl.SSLContext;
import javax.net.ssl.TrustManagerFactory;

/**
 * 전환 2단계: Argo CD Application(ticketing)의 경로를 대기 overlay에서 활성 overlay로 바꾼다.
 * 그러면 Argo CD가 migrate Job을 만들고 backend를 0 -> 2개로 올린다(apps/ticket/k8s/overlays/aks-standby/README.md).
 *
 * 방법: AKS API 서버에 Application CR을 직접 patch 한다(Git commit 이 아니다).
 *   - GitHub 쓰기 토큰(오래 사는 비밀)을 함수에 두지 않아도 되고, GitHub 장애 · Argo CD 폴링 주기(3분)에 묶이지 않는다
 *   - 인증: 함수 관리 ID의 Entra 토큰(AKS 서버 앱 대상). 로컬 계정이 꺼진 클러스터라 다른 방법이 없다
 *   - 권한: argocd 네임스페이스의 applications 에 get · patch (Role + RoleBinding, 대상 = 관리 ID의 object ID)
 *   - 경로: 함수 -> API 서버 공용 주소(NAT) 443. 인증서는 클러스터 CA(AKS_CA_CERT_BASE64)로 검증한다
 *
 * root Application 이 selfHeal 로 자식 Application 을 Git 내용(대기 경로)으로 되돌리므로, 먼저 root 의 자동 동기화를 끈다.
 * Git(k8s/argocd 의 파일 이름)은 사람이 나중에 활성으로 맞추고 root 자동 동기화를 다시 켠다(docs/runbook-failover-failback.md).
 * 멱등: 경로가 이미 활성이면 아무것도 하지 않고 성공한다. 대기도 활성도 아닌 경로면 건드리지 않고 실패한다.
 */
public final class ArgoCdSwitchStep implements FailoverRunner.Step {

    public static final String NAME = "SWITCH_ARGOCD";

    /** AKS Entra ID 서버 앱 ID(모든 테넌트 공통 상수). bootstrap-argocd/locals.tf 의 aks.server_id 와 같다 */
    static final String AKS_SERVER_APP_ID = "6dae42f8-4368-4678-94ff-3960e28e3630";

    enum Action {
        SWITCH, ALREADY_ACTIVE
    }

    private final Function<String, String> tokens;

    /** @param tokens scope -> 액세스 토큰(관리 ID) */
    public ArgoCdSwitchStep(Function<String, String> tokens) {
        this.tokens = tokens;
    }

    @Override
    public String name() {
        return NAME;
    }

    @Override
    public String run(Logger log) throws IOException, InterruptedException {
        Api api = new Api();
        String current = sourcePath(api.get(api.application));
        if (decide(current, api.standbyPath, api.activePath) == Action.ALREADY_ACTIVE) {
            log.info(() -> "Application 경로가 이미 활성이다: " + current);
            return "이미 활성 경로(" + current + ")";
        }

        // 순서가 중요하다. root 를 먼저 꺼야 자식 patch 가 되돌려지지 않는다
        api.patch(api.root, "{\"spec\":{\"syncPolicy\":{\"automated\":null}}}");
        log.info(() -> "root Application 의 자동 동기화를 껐다: " + api.root);
        api.patch(api.application, "{\"spec\":{\"source\":{\"path\":" + jsonString(api.activePath) + "}}}");

        String after = sourcePath(api.get(api.application));
        if (!api.activePath.equals(after)) {
            throw new IllegalStateException("patch 뒤에도 경로가 바뀌지 않았다: " + after);
        }
        return "경로 " + current + " -> " + after + ". root(" + api.root + ") 자동 동기화 끔";
    }

    @Override
    public String describe(Logger log) throws IOException, InterruptedException {
        Api api = new Api();
        String current = sourcePath(api.get(api.application));
        boolean rootAutomated = automated(api.get(api.root));
        if (decide(current, api.standbyPath, api.activePath) == Action.ALREADY_ACTIVE) {
            return "이미 활성 경로(" + current + "). 실행해도 바꾸는 것이 없다";
        }
        return "root(" + api.root + ") 자동 동기화 " + (rootAutomated ? "켜짐 -> 끈다" : "이미 꺼짐")
                + ", " + api.application + " 경로 " + current + " -> " + api.activePath;
    }

    static Action decide(String currentPath, String standbyPath, String activePath) {
        if (activePath.equals(currentPath)) {
            return Action.ALREADY_ACTIVE;
        }
        if (standbyPath.equals(currentPath)) {
            return Action.SWITCH;
        }
        throw new IllegalStateException("Application 경로가 대기(" + standbyPath + ")도 활성(" + activePath
                + ")도 아니다: " + currentPath);
    }

    /** Application JSON의 spec.source.path. 없으면 null. */
    static String sourcePath(String applicationJson) {
        Object source = field(field(parse(applicationJson), "spec"), "source");
        Object path = field(source, "path");
        return path == null ? null : String.valueOf(path);
    }

    /** Application JSON에 spec.syncPolicy.automated 가 있는지. */
    static boolean automated(String applicationJson) {
        return field(field(field(parse(applicationJson), "spec"), "syncPolicy"), "automated") != null;
    }

    private static Object parse(String json) {
        try (JsonReader reader = JsonProviders.createReader(json)) {
            return reader.readUntyped();
        } catch (IOException e) {
            throw new IllegalStateException("Application JSON을 읽지 못했다", e);
        }
    }

    private static Object field(Object object, String name) {
        return object instanceof Map<?, ?> map ? map.get(name) : null;
    }

    static String jsonString(String value) {
        return "\"" + value.replace("\\", "\\\\").replace("\"", "\\\"") + "\"";
    }

    /** 호출 한 번에 쓰는 API 서버 연결. 설정은 실행할 때 읽는다(설정이 없어도 서명 검증 · 구독 확정은 동작하게). */
    private final class Api {
        final String server = Env.required("AKS_API_SERVER").replaceAll("/+$", "");
        final String namespace = Env.optional("ARGOCD_NAMESPACE", "argocd");
        final String application = Env.optional("ARGOCD_APPLICATION", "ticketing");
        final String root = Env.optional("ARGOCD_ROOT_APPLICATION", "root");
        final String standbyPath = Env.optional("ARGOCD_STANDBY_PATH", "k8s/overlays/aks-standby");
        final String activePath = Env.optional("ARGOCD_ACTIVE_PATH", "k8s/overlays/aks");
        final String token = tokens.apply(Env.optional("AKS_SERVER_APP_ID", AKS_SERVER_APP_ID) + "/.default");
        final HttpClient http = HttpClient.newBuilder()
                .sslContext(clusterCa(Env.required("AKS_CA_CERT_BASE64")))
                .connectTimeout(Duration.ofSeconds(10))
                .build();

        String get(String name) throws IOException, InterruptedException {
            return send(request(name).GET().build(), name);
        }

        void patch(String name, String mergePatch) throws IOException, InterruptedException {
            send(request(name)
                    .header("Content-Type", "application/merge-patch+json")
                    .method("PATCH", HttpRequest.BodyPublishers.ofString(mergePatch))
                    .build(), name);
        }

        private HttpRequest.Builder request(String name) {
            if (!name.matches("[a-z0-9]([-a-z0-9.]*[a-z0-9])?") || !namespace.matches("[a-z0-9]([-a-z0-9]*[a-z0-9])?")) {
                throw new IllegalStateException("Application 이름 · 네임스페이스 설정이 잘못됐다");
            }
            return HttpRequest.newBuilder(URI.create(server + "/apis/argoproj.io/v1alpha1/namespaces/" + namespace
                            + "/applications/" + name))
                    .timeout(Duration.ofSeconds(20))
                    .header("Authorization", "Bearer " + token)
                    .header("Accept", "application/json");
        }

        private String send(HttpRequest request, String name) throws IOException, InterruptedException {
            HttpResponse<String> response = http.send(request, HttpResponse.BodyHandlers.ofString());
            if (response.statusCode() / 100 != 2) {
                // 401 = 토큰 대상(서버 앱 ID) 문제, 403 = Role · RoleBinding 없음, 404 = Application 이름 · 네임스페이스
                throw new IOException("AKS API " + request.method() + " applications/" + name + " -> HTTP "
                        + response.statusCode());
            }
            return response.body();
        }
    }

    /** 클러스터 CA(PEM을 base64로 감싼 값. kube_config 의 cluster_ca_certificate 그대로)만 믿는 TLS 설정. */
    static SSLContext clusterCa(String base64Pem) {
        try {
            byte[] pem = Base64.getMimeDecoder().decode(base64Pem);
            KeyStore store = KeyStore.getInstance(KeyStore.getDefaultType());
            store.load(null, null);
            int index = 0;
            for (var certificate : CertificateFactory.getInstance("X.509")
                    .generateCertificates(new ByteArrayInputStream(pem))) {
                store.setCertificateEntry("aks-ca-" + index++, certificate);
            }
            if (index == 0) {
                throw new IllegalStateException("AKS_CA_CERT_BASE64 에 인증서가 없다");
            }
            TrustManagerFactory trust = TrustManagerFactory.getInstance(TrustManagerFactory.getDefaultAlgorithm());
            trust.init(store);
            SSLContext context = SSLContext.getInstance("TLS");
            context.init(null, trust.getTrustManagers(), null);
            return context;
        } catch (GeneralSecurityException | IOException | IllegalArgumentException e) {
            throw new IllegalStateException("AKS_CA_CERT_BASE64 를 읽지 못했다", e);
        }
    }
}
