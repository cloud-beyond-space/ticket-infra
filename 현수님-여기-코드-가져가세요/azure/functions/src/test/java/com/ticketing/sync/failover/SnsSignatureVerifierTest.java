package com.ticketing.sync.failover;

import static org.junit.jupiter.api.Assertions.assertDoesNotThrow;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.ticketing.sync.failover.SnsSignatureVerifier.InvalidSignatureException;
import java.net.URI;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class SnsSignatureVerifierTest {

    private static final String NOW = "2026-12-18T07:00:05.123Z";

    private final List<URI> downloaded = new ArrayList<>();
    private final SnsSignatureVerifier verifier = new SnsSignatureVerifier(url -> {
        downloaded.add(url);
        return SnsTestMessages.KEYS.getPublic();
    });

    @Test
    void 알림의_서명_대상은_정해진_순서와_줄바꿈을_따른다() {
        Map<String, String> fields = SnsTestMessages.notification("line1\nline2 \"quoted\"", NOW);
        SnsMessage message = SnsMessage.parse(SnsTestMessages.json(fields));

        // AWS 문서: Message, MessageId, Subject(있을 때만), Timestamp, TopicArn, Type. 값은 이스케이프를 푼 원문, 끝에 줄바꿈 하나
        assertEquals("Message\nline1\nline2 \"quoted\"\n"
                + "MessageId\n22b80b92-fdea-4c2c-8f9d-bdfb0c7bf324\n"
                + "Subject\nALARM: \"ticket-alb-health\" in US East (N. Virginia)\n"
                + "Timestamp\n" + NOW + "\n"
                + "TopicArn\n" + SnsTestMessages.TOPIC + "\n"
                + "Type\nNotification\n", message.stringToSign());
    }

    @Test
    void Subject가_없으면_서명_대상에서_뺀다() {
        Map<String, String> fields = SnsTestMessages.notification("hello", NOW);
        fields.remove("Subject");
        SnsMessage message = SnsMessage.parse(SnsTestMessages.json(fields));

        assertNull(message.subject());
        assertEquals("Message\nhello\nMessageId\n22b80b92-fdea-4c2c-8f9d-bdfb0c7bf324\n"
                + "Timestamp\n" + NOW + "\nTopicArn\n" + SnsTestMessages.TOPIC + "\nType\nNotification\n",
                message.stringToSign());
    }

    @Test
    void 구독_확인의_서명_대상에는_SubscribeURL과_Token이_들어간다() {
        Map<String, String> fields = SnsTestMessages.subscriptionConfirmation(NOW);
        SnsMessage message = SnsMessage.parse(SnsTestMessages.json(fields));

        assertEquals("Message\n" + fields.get("Message") + "\n"
                + "MessageId\n" + fields.get("MessageId") + "\n"
                + "SubscribeURL\n" + fields.get("SubscribeURL") + "\n"
                + "Timestamp\n" + NOW + "\n"
                + "Token\n" + fields.get("Token") + "\n"
                + "TopicArn\n" + SnsTestMessages.TOPIC + "\n"
                + "Type\nSubscriptionConfirmation\n", message.stringToSign());
    }

    @Test
    void 서명_버전_1과_2를_모두_검증한다() {
        Map<String, String> v2 = SnsTestMessages.notification("hello", NOW);
        assertDoesNotThrow(() -> verifier.verify(SnsMessage.parse(SnsTestMessages.signedJson(v2))));

        Map<String, String> v1 = SnsTestMessages.notification("hello", NOW);
        v1.put("SignatureVersion", "1");
        assertDoesNotThrow(() -> verifier.verify(SnsMessage.parse(SnsTestMessages.signedJson(v1))));

        assertDoesNotThrow(() -> verifier.verify(SnsMessage.parse(
                SnsTestMessages.signedJson(SnsTestMessages.subscriptionConfirmation(NOW)))));
        assertEquals(List.of(URI.create(SnsTestMessages.CERT_URL)), downloaded.stream().distinct().toList());
    }

    @Test
    void 버전과_다른_해시로_서명한_메시지는_거부한다() {
        Map<String, String> fields = SnsTestMessages.notification("hello", NOW);
        SnsMessage unsigned = SnsMessage.parse(SnsTestMessages.json(fields));
        // SignatureVersion 은 2(SHA256)인데 SHA1로 서명했다
        fields.put("Signature", SnsTestMessages.sign(unsigned.stringToSign(), "1"));

        assertThrows(InvalidSignatureException.class,
                () -> verifier.verify(SnsMessage.parse(SnsTestMessages.json(fields))));
    }

    @ParameterizedTest
    @ValueSource(strings = {"Message", "MessageId", "Subject", "Timestamp", "TopicArn"})
    void 서명한_뒤에_바뀐_필드가_있으면_거부한다(String field) {
        String signed = SnsTestMessages.signedJson(SnsTestMessages.notification("hello", NOW));
        SnsMessage original = SnsMessage.parse(signed);
        Map<String, String> tampered = SnsTestMessages.notification("hello", NOW);
        tampered.put("Signature", original.signature());
        // 리전은 그대로 두고 값만 바꾼다(TopicArn 은 계정 번호를 바꾼다)
        tampered.put(field, "TopicArn".equals(field)
                ? "arn:aws:sns:us-east-1:999999999999:ticket-failover"
                : tampered.get(field) + "x");

        assertThrows(InvalidSignatureException.class,
                () -> verifier.verify(SnsMessage.parse(SnsTestMessages.json(tampered))));
    }

    @Test
    void 서명이_없거나_base64가_아니거나_버전을_모르면_거부한다() {
        Map<String, String> missing = SnsTestMessages.notification("hello", NOW);
        assertThrows(InvalidSignatureException.class,
                () -> verifier.verify(SnsMessage.parse(SnsTestMessages.json(missing))));

        Map<String, String> garbage = SnsTestMessages.notification("hello", NOW);
        garbage.put("Signature", "!!!not-base64!!!");
        assertThrows(InvalidSignatureException.class,
                () -> verifier.verify(SnsMessage.parse(SnsTestMessages.json(garbage))));

        Map<String, String> version = SnsTestMessages.notification("hello", NOW);
        version.put("SignatureVersion", "3");
        assertThrows(InvalidSignatureException.class,
                () -> verifier.verify(SnsMessage.parse(SnsTestMessages.signedJson(version))));
    }

    @ParameterizedTest
    @ValueSource(strings = {
            "http://sns.us-east-1.amazonaws.com/cert.pem",                  // https 아님
            "https://sns.us-east-1.amazonaws.com.evil.example/cert.pem",    // 뒤에 다른 도메인
            "https://evil.example/sns.us-east-1.amazonaws.com/cert.pem",    // 경로에만 있음
            "https://sns.us-east-1.amazonaws.com@evil.example/cert.pem",    // 사용자 정보로 위장
            "https://sns.us-east-1.amazonaws.com:8443/cert.pem",            // 다른 포트
            "https://xsns.us-east-1.amazonaws.com/cert.pem",                // 다른 호스트
            "https://s3.us-east-1.amazonaws.com/bucket/cert.pem",           // SNS가 아닌 AWS 주소
            "https://sns.ap-northeast-2.amazonaws.com/cert.pem",            // 토픽과 다른 리전
            "https://sns.us-east-1.amazonaws.com/cert.txt",                 // .pem 아님
            "not a url",
    })
    void SNS_주소가_아닌_인증서_URL은_내려받지_않고_거부한다(String certUrl) {
        Map<String, String> fields = SnsTestMessages.notification("hello", NOW);
        fields.put("SigningCertURL", certUrl);
        String body = SnsTestMessages.signedJson(fields);

        assertThrows(InvalidSignatureException.class, () -> verifier.verify(SnsMessage.parse(body)));
        assertEquals(List.of(), downloaded, "인증서를 내려받으면 안 된다");
    }

    @Test
    void 인증서_URL이_없으면_거부한다() {
        Map<String, String> fields = SnsTestMessages.notification("hello", NOW);
        fields.remove("SigningCertURL");
        assertThrows(InvalidSignatureException.class,
                () -> verifier.verify(SnsMessage.parse(SnsTestMessages.signedJson(fields))));
    }

    @Test
    void 토픽_리전을_ARN에서_읽는다() {
        assertEquals("us-east-1", SnsMessage.parse(
                SnsTestMessages.json(SnsTestMessages.notification("hello", NOW))).topicRegion());
        Map<String, String> fields = SnsTestMessages.notification("hello", NOW);
        fields.put("TopicArn", "not-an-arn");
        assertNull(SnsMessage.parse(SnsTestMessages.json(fields)).topicRegion());
    }

    @Test
    void toString에_본문과_서명과_토큰이_없다() {
        SnsMessage message = SnsMessage.parse(
                SnsTestMessages.signedJson(SnsTestMessages.subscriptionConfirmation(NOW)));
        String text = message.toString();
        assertFalse(text.contains(message.token()));
        assertFalse(text.contains(message.signature()));
        assertFalse(text.contains("ConfirmSubscription"));
    }
}
