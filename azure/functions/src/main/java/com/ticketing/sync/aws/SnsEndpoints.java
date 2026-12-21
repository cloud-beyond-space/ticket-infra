package com.ticketing.sync.aws;

import com.ticketing.sync.failover.FailoverHandler;
import com.ticketing.sync.failover.SnsSignatureVerifier;
import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.security.PublicKey;
import java.security.cert.CertificateException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.time.Duration;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

/**
 * SNS 공용 주소(sns.{리전}.amazonaws.com)를 부르는 부분: 서명 인증서 내려받기, 구독 확정.
 * 주소가 SNS인지는 부르는 쪽(SnsSignatureVerifier.requireSnsUrl)이 먼저 확인한다. 여기서는 리디렉션을 따라가지 않는다.
 * 인터넷(NAT)으로 나간다. AWS 자격 증명은 쓰지 않는다.
 */
public final class SnsEndpoints implements SnsSignatureVerifier.CertificateSource, FailoverHandler.SubscriptionConfirmer {

    private final HttpClient http = HttpClient.newBuilder()
            .followRedirects(HttpClient.Redirect.NEVER)
            .connectTimeout(Duration.ofSeconds(5))
            .build();

    // 인증서는 가끔만 바뀐다. 인스턴스가 살아 있는 동안 URL별로 기억한다
    private final Map<URI, X509Certificate> certificates = new ConcurrentHashMap<>();

    @Override
    public PublicKey publicKey(URI certUrl) {
        X509Certificate certificate = certificates.computeIfAbsent(certUrl, this::download);
        try {
            // 만료된 인증서로 서명한 메시지는 받지 않는다
            certificate.checkValidity();
        } catch (CertificateException e) {
            certificates.remove(certUrl);
            throw new SnsSignatureVerifier.InvalidSignatureException("서명 인증서의 유효 기간이 아니다");
        }
        return certificate.getPublicKey();
    }

    @Override
    public void confirm(URI subscribeUrl) {
        get(subscribeUrl);
    }

    private X509Certificate download(URI certUrl) {
        byte[] pem = get(certUrl);
        try {
            return (X509Certificate) CertificateFactory.getInstance("X.509")
                    .generateCertificate(new ByteArrayInputStream(pem));
        } catch (CertificateException e) {
            throw new SnsSignatureVerifier.InvalidSignatureException("서명 인증서를 읽지 못했다");
        }
    }

    private byte[] get(URI url) {
        try {
            HttpResponse<byte[]> response = http.send(
                    HttpRequest.newBuilder(url).timeout(Duration.ofSeconds(10)).GET().build(),
                    HttpResponse.BodyHandlers.ofByteArray());
            if (response.statusCode() != 200) {
                // URL의 쿼리에는 토큰이 있을 수 있어 호스트 · 경로만 남긴다
                throw new IllegalStateException("SNS 호출 실패: " + url.getHost() + url.getPath() + " -> HTTP "
                        + response.statusCode());
            }
            return response.body();
        } catch (IOException e) {
            throw new IllegalStateException("SNS 호출 실패: " + url.getHost() + url.getPath(), e);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("SNS 호출이 중단됐다", e);
        }
    }
}
