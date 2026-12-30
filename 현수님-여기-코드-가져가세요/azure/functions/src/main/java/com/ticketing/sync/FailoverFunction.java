package com.ticketing.sync;

import com.microsoft.azure.functions.ExecutionContext;
import com.microsoft.azure.functions.HttpMethod;
import com.microsoft.azure.functions.HttpRequestMessage;
import com.microsoft.azure.functions.HttpResponseMessage;
import com.microsoft.azure.functions.HttpStatus;
import com.microsoft.azure.functions.annotation.AuthorizationLevel;
import com.microsoft.azure.functions.annotation.FunctionName;
import com.microsoft.azure.functions.annotation.HttpTrigger;
import com.ticketing.sync.aws.SnsEndpoints;
import com.ticketing.sync.azure.ArgoCdSwitchStep;
import com.ticketing.sync.azure.AzureClients;
import com.ticketing.sync.azure.FailoverStateBlob;
import com.ticketing.sync.azure.MysqlReplicationStep;
import com.ticketing.sync.failover.AlarmFilter;
import com.ticketing.sync.failover.FailoverHandler;
import com.ticketing.sync.failover.FailoverRunner;
import com.ticketing.sync.failover.SnsSignatureVerifier;
import java.time.Clock;
import java.time.Duration;
import java.util.Arrays;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Optional;
import java.util.Set;

/**
 * 자동 장애 전환(AWS -> Azure 승격).
 *   Route 53 상태 확인 실패 -> CloudWatch 경보(us-east-1) -> SNS -> HTTPS 구독 -> (이 함수)
 *     1) Azure MySQL 복제 해제(승격)   2) Argo CD Application 경로를 aks-standby -> aks 로
 *
 * 되돌릴 수 없는 동작이라 여러 겹으로 막는다(functions/README.md 의 "장애 전환 함수")
 *   함수 키(URL의 code) · SNS 서명 검증 · 토픽 허용 목록 · ALARM 상태만 · 한 번만(마커 Blob) · dry-run(기본 켜짐)
 * 복귀(failback)는 자동으로 하지 않는다. OK 알림은 무시한다.
 */
public class FailoverFunction {

    private static final class Holder {
        static final SnsEndpoints SNS = new SnsEndpoints();

        static final FailoverHandler HANDLER = new FailoverHandler(
                new SnsSignatureVerifier(SNS),
                new AlarmFilter(
                        list("FAILOVER_SNS_TOPIC_ARNS"),
                        list("FAILOVER_ALARM_NAMES"),
                        Duration.ofMinutes(minutes("FAILOVER_MAX_MESSAGE_AGE_MINUTES", 60))),
                new FailoverRunner(
                        new FailoverStateBlob(
                                AzureClients.blob(),
                                Env.optional("FAILOVER_STATE_CONTAINER", "failover-state"),
                                Env.optional("FAILOVER_STATE_BLOB", "failover.json")),
                        // 순서 고정: 복제를 끊은 뒤에 앱을 올린다. 복제가 걸린 채로 backend · migrate 가 쓰면 데이터가 갈라진다
                        List.of(
                                new MysqlReplicationStep(AzureClients::keyVault),
                                new ArgoCdSwitchStep(AzureClients::accessToken)),
                        Duration.ofMinutes(minutes("FAILOVER_STEP_STALE_MINUTES", 10)),
                        Clock.systemUTC()),
                SNS,
                dryRun(),
                Clock.systemUTC());
    }

    /**
     * authLevel FUNCTION: SNS 구독 주소에 함수 키를 붙인다(https://{앱}.azurewebsites.net/api/failover?code={키}).
     * SNS는 사용자 지정 헤더를 보낼 수 없어 쿼리로만 줄 수 있다. 키만 믿지 않고 서명을 따로 검증한다.
     */
    @FunctionName("Failover")
    public HttpResponseMessage run(
            @HttpTrigger(
                    name = "request",
                    methods = {HttpMethod.POST},
                    authLevel = AuthorizationLevel.FUNCTION,
                    route = "failover") HttpRequestMessage<Optional<String>> request,
            final ExecutionContext context) {
        FailoverHandler.Response response = Holder.HANDLER.handle(
                request.getBody().orElse(""), context.getInvocationId(), context.getLogger());
        return request.createResponseBuilder(HttpStatus.valueOf(response.status()))
                .header("Content-Type", "text/plain; charset=utf-8")
                .body(response.body())
                .build();
    }

    /** 글자 그대로 false 일 때만 실제로 실행한다. 설정이 없거나 오타면 dry-run 이다. */
    static boolean dryRun() {
        return !"false".equalsIgnoreCase(Env.optional("FAILOVER_DRY_RUN", "true"));
    }

    /** 쉼표로 나눈 목록. 비어 있으면 빈 집합. */
    static Set<String> list(String name) {
        Set<String> values = new LinkedHashSet<>();
        Arrays.stream(Env.optional(name, "").split(","))
                .map(String::trim)
                .filter(value -> !value.isEmpty())
                .forEach(values::add);
        return values;
    }

    private static long minutes(String name, long defaultValue) {
        String value = Env.optional(name, "");
        if (value.isEmpty()) {
            return defaultValue;
        }
        long minutes = Long.parseLong(value);
        if (minutes <= 0) {
            throw new IllegalStateException(name + " 는 1 이상이어야 한다");
        }
        return minutes;
    }
}
