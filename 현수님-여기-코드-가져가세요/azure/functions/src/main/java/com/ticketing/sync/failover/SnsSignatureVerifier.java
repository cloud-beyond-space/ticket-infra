package com.ticketing.sync.failover;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.PublicKey;
import java.security.Signature;
import java.util.Base64;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * SNS 메시지 서명 검증. 함수 URL은 공용이라, 서명이 맞지 않는 요청은 어떤 동작도 하지 않고 버린다.
 *
 *  1) SigningCertURL: https, 호스트가 sns.{리전}.amazonaws.com, 경로가 .pem, 리전이 TopicArn의 리전과 같아야 한다.
 *     메시지 안의 URL을 그대로 믿고 내려받지 않는다(공격자가 자기 인증서를 가리킬 수 있다)
 *  2) SignatureVersion 1 = SHA1withRSA, 2 = SHA256withRSA
 *  3) 서명 대상 문자열은 SnsMessage.stringToSign()
 */
public final class SnsSignatureVerifier {

    /** 인증서 URL에서 공개 키를 얻는다. 내려받기 · 유효 기간 확인은 구현 쪽에서 한다. */
    public interface CertificateSource {
        PublicKey publicKey(URI certUrl);
    }

    public static final class InvalidSignatureException extends RuntimeException {
        private static final long serialVersionUID = 1L;

        public InvalidSignatureException(String message) {
            super(message);
        }
    }

    // 표준 파티션만 받는다(amazonaws.com). 중국 · GovCloud 토픽은 쓰지 않는다
    private static final Pattern SNS_HOST = Pattern.compile("sns\\.([a-z0-9-]+)\\.amazonaws\\.com");

    private final CertificateSource certificates;

    public SnsSignatureVerifier(CertificateSource certificates) {
        this.certificates = certificates;
    }

    /** 서명이 맞지 않으면 InvalidSignatureException. */
    public void verify(SnsMessage message) {
        String algorithm = algorithm(message.signatureVersion());
        URI certUrl = requireSnsUrl(message.signingCertUrl(), message.topicRegion(), "SigningCertURL");
        if (certUrl.getPath() == null || !certUrl.getPath().endsWith(".pem")) {
            throw new InvalidSignatureException("SigningCertURL 경로가 .pem 이 아니다");
        }
        if (message.signature() == null || message.signature().isBlank()) {
            throw new InvalidSignatureException("Signature 가 없다");
        }

        byte[] signature;
        String stringToSign;
        try {
            signature = Base64.getDecoder().decode(message.signature().trim());
            stringToSign = message.stringToSign();
        } catch (IllegalArgumentException e) {
            throw new InvalidSignatureException("서명 대상이 올바르지 않다: " + e.getMessage());
        }

        boolean valid;
        try {
            Signature verifier = Signature.getInstance(algorithm);
            verifier.initVerify(certificates.publicKey(certUrl));
            verifier.update(stringToSign.getBytes(StandardCharsets.UTF_8));
            valid = verifier.verify(signature);
        } catch (GeneralSecurityException e) {
            throw new InvalidSignatureException("서명을 검증하지 못했다: " + e.getClass().getSimpleName());
        }
        if (!valid) {
            throw new InvalidSignatureException("서명이 맞지 않는다");
        }
    }

    static String algorithm(String signatureVersion) {
        if ("1".equals(signatureVersion)) {
            return "SHA1withRSA";
        }
        if ("2".equals(signatureVersion)) {
            return "SHA256withRSA";
        }
        throw new InvalidSignatureException("지원하지 않는 SignatureVersion 이다: " + signatureVersion);
    }

    /**
     * SNS가 주는 URL(SigningCertURL · SubscribeURL)이 정말 SNS 주소인지 본다.
     * https, 기본 포트, 사용자 정보 없음, 호스트 sns.{리전}.amazonaws.com, 리전은 토픽의 리전.
     */
    public static URI requireSnsUrl(String url, String topicRegion, String field) {
        if (url == null || url.isBlank()) {
            throw new InvalidSignatureException(field + " 가 없다");
        }
        URI uri;
        try {
            uri = URI.create(url.trim());
        } catch (IllegalArgumentException e) {
            throw new InvalidSignatureException(field + " 가 URL이 아니다");
        }
        if (!"https".equals(uri.getScheme()) || uri.getHost() == null
                || uri.getUserInfo() != null || (uri.getPort() != -1 && uri.getPort() != 443)) {
            throw new InvalidSignatureException(field + " 는 https://sns.{리전}.amazonaws.com 이어야 한다");
        }
        Matcher matcher = SNS_HOST.matcher(uri.getHost());
        if (!matcher.matches()) {
            throw new InvalidSignatureException(field + " 의 호스트가 SNS가 아니다: " + uri.getHost());
        }
        if (topicRegion == null || !topicRegion.equals(matcher.group(1))) {
            throw new InvalidSignatureException(field + " 의 리전이 TopicArn 의 리전과 다르다");
        }
        return uri;
    }
}
