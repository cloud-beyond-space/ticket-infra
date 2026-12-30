package com.ticketing.sync.failover;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.Signature;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Map;

/** 테스트용 SNS 본문. 테스트 안에서 만든 RSA 키로 실제와 같은 방식으로 서명한다. */
final class SnsTestMessages {

    static final String TOPIC = "arn:aws:sns:us-east-1:111122223333:ticket-failover";
    static final String CERT_URL = "https://sns.us-east-1.amazonaws.com/SimpleNotificationService-0123456789abcdef.pem";
    static final KeyPair KEYS = generate();

    private SnsTestMessages() {
    }

    private static KeyPair generate() {
        try {
            KeyPairGenerator generator = KeyPairGenerator.getInstance("RSA");
            generator.initialize(2048);
            return generator.generateKeyPair();
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }

    /** CloudWatch 경보가 SNS로 보내는 Message. */
    static String alarmMessage(String alarmName, String newState) {
        return "{\"AlarmName\":\"" + alarmName + "\",\"AlarmDescription\":\"ALB health check\","
                + "\"AWSAccountId\":\"111122223333\",\"NewStateValue\":\"" + newState + "\","
                + "\"NewStateReason\":\"Threshold Crossed: 3 datapoints were less than the threshold (1.0).\","
                + "\"StateChangeTime\":\"2026-12-18T07:00:00.000+0000\",\"Region\":\"US East (N. Virginia)\","
                + "\"OldStateValue\":\"OK\",\"Trigger\":{\"MetricName\":\"HealthCheckStatus\",\"Namespace\":\"AWS/Route53\"}}";
    }

    static Map<String, String> notification(String message, String timestamp) {
        Map<String, String> fields = new LinkedHashMap<>();
        fields.put("Type", "Notification");
        fields.put("MessageId", "22b80b92-fdea-4c2c-8f9d-bdfb0c7bf324");
        fields.put("TopicArn", TOPIC);
        fields.put("Subject", "ALARM: \"ticket-alb-health\" in US East (N. Virginia)");
        fields.put("Message", message);
        fields.put("Timestamp", timestamp);
        fields.put("SignatureVersion", "2");
        fields.put("SigningCertURL", CERT_URL);
        fields.put("UnsubscribeURL", "https://sns.us-east-1.amazonaws.com/?Action=Unsubscribe&SubscriptionArn=x");
        return fields;
    }

    static Map<String, String> subscriptionConfirmation(String timestamp) {
        Map<String, String> fields = new LinkedHashMap<>();
        fields.put("Type", "SubscriptionConfirmation");
        fields.put("MessageId", "165545c9-2a5c-472c-8df2-7ff2be2b3b1b");
        fields.put("Token", "2336412f37fb687f5d51e6e241d09c805a5a57b30d712f794cc5f6a988666d92");
        fields.put("TopicArn", TOPIC);
        fields.put("Message", "You have chosen to subscribe to the topic " + TOPIC + ".\nTo confirm, visit the SubscribeURL.");
        fields.put("SubscribeURL", "https://sns.us-east-1.amazonaws.com/?Action=ConfirmSubscription&TopicArn=" + TOPIC
                + "&Token=2336412f37fb687f5d51e6e241d09c805a5a57b30d712f794cc5f6a988666d92");
        fields.put("Timestamp", timestamp);
        fields.put("SignatureVersion", "1");
        fields.put("SigningCertURL", CERT_URL);
        return fields;
    }

    /** 필드로 서명 대상 문자열을 만들어 서명하고 Signature 를 채운 JSON 본문을 돌려준다. */
    static String signedJson(Map<String, String> fields) {
        Map<String, String> copy = new LinkedHashMap<>(fields);
        SnsMessage unsigned = SnsMessage.parse(json(copy));
        copy.put("Signature", sign(unsigned.stringToSign(), copy.get("SignatureVersion")));
        return json(copy);
    }

    static String sign(String stringToSign, String signatureVersion) {
        try {
            Signature signer = Signature.getInstance("1".equals(signatureVersion) ? "SHA1withRSA" : "SHA256withRSA");
            signer.initSign(KEYS.getPrivate());
            signer.update(stringToSign.getBytes(StandardCharsets.UTF_8));
            return Base64.getEncoder().encodeToString(signer.sign());
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }

    static String json(Map<String, String> fields) {
        StringBuilder builder = new StringBuilder("{");
        for (Map.Entry<String, String> field : fields.entrySet()) {
            if (builder.length() > 1) {
                builder.append(',');
            }
            builder.append('"').append(field.getKey()).append("\":\"").append(escape(field.getValue())).append('"');
        }
        return builder.append('}').toString();
    }

    private static String escape(String value) {
        return value.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n");
    }
}
