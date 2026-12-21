package com.ticketing.sync.failover;

import com.azure.json.JsonProviders;
import com.azure.json.JsonReader;
import java.io.IOException;
import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.format.DateTimeParseException;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * Amazon SNS가 HTTPS 구독으로 보내는 본문(JSON) 한 건.
 * 원본 메시지 전달(raw message delivery)을 켠 구독은 이 봉투가 없어 서명을 검증할 수 없다. 꺼 둔다.
 */
public record SnsMessage(
        String type,
        String messageId,
        String topicArn,
        String subject,
        String message,
        String timestamp,
        String signatureVersion,
        String signature,
        String signingCertUrl,
        String subscribeUrl,
        String token) {

    public static final String NOTIFICATION = "Notification";
    public static final String SUBSCRIPTION_CONFIRMATION = "SubscriptionConfirmation";
    public static final String UNSUBSCRIBE_CONFIRMATION = "UnsubscribeConfirmation";

    @SuppressWarnings("unchecked")
    public static SnsMessage parse(String json) {
        if (json == null || json.isBlank()) {
            throw new IllegalArgumentException("빈 본문");
        }
        Object root;
        try (JsonReader reader = JsonProviders.createReader(json)) {
            root = reader.readUntyped();
        } catch (IOException e) {
            throw new IllegalArgumentException("SNS 본문 JSON을 읽지 못했다", e);
        }
        if (!(root instanceof Map)) {
            throw new IllegalArgumentException("SNS 본문이 JSON 객체가 아니다");
        }
        Map<String, Object> map = (Map<String, Object>) root;
        return new SnsMessage(
                string(map, "Type"),
                string(map, "MessageId"),
                string(map, "TopicArn"),
                string(map, "Subject"),
                string(map, "Message"),
                string(map, "Timestamp"),
                string(map, "SignatureVersion"),
                string(map, "Signature"),
                string(map, "SigningCertURL"),
                string(map, "SubscribeURL"),
                string(map, "Token"));
    }

    private static String string(Map<String, Object> map, String key) {
        Object value = map.get(key);
        return value == null ? null : String.valueOf(value);
    }

    public boolean isNotification() {
        return NOTIFICATION.equals(type);
    }

    public boolean isSubscriptionConfirmation() {
        return SUBSCRIPTION_CONFIRMATION.equals(type);
    }

    public boolean isUnsubscribeConfirmation() {
        return UNSUBSCRIBE_CONFIRMATION.equals(type);
    }

    /**
     * 서명 대상 문자열. AWS 문서 "Verifying the signatures of Amazon SNS messages"의 규칙이다.
     *   - 이름과 값을 한 줄씩 "이름\n값\n"으로 잇는다. 마지막 값 뒤에도 줄바꿈이 하나 있다
     *   - 이름은 정해진 순서(바이트 정렬 순서)로만 넣는다. 다른 필드는 넣지 않는다
     *   - Notification                : Message, MessageId, Subject(있을 때만), Timestamp, TopicArn, Type
     *   - (Un)SubscribeConfirmation   : Message, MessageId, SubscribeURL, Timestamp, Token, TopicArn, Type
     * 값은 JSON 이스케이프를 푼 원래 문자열이다(파서가 이미 풀어 준다).
     */
    public String stringToSign() {
        List<String[]> fields = new ArrayList<>();
        if (isNotification()) {
            fields.add(new String[] {"Message", message});
            fields.add(new String[] {"MessageId", messageId});
            if (subject != null) {
                fields.add(new String[] {"Subject", subject});
            }
            fields.add(new String[] {"Timestamp", timestamp});
            fields.add(new String[] {"TopicArn", topicArn});
            fields.add(new String[] {"Type", type});
        } else if (isSubscriptionConfirmation() || isUnsubscribeConfirmation()) {
            fields.add(new String[] {"Message", message});
            fields.add(new String[] {"MessageId", messageId});
            fields.add(new String[] {"SubscribeURL", subscribeUrl});
            fields.add(new String[] {"Timestamp", timestamp});
            fields.add(new String[] {"Token", token});
            fields.add(new String[] {"TopicArn", topicArn});
            fields.add(new String[] {"Type", type});
        } else {
            throw new IllegalArgumentException("알 수 없는 SNS 메시지 종류다: " + type);
        }

        StringBuilder builder = new StringBuilder();
        for (String[] field : fields) {
            if (field[1] == null) {
                throw new IllegalArgumentException("SNS 메시지에 " + field[0] + " 가 없다");
            }
            builder.append(field[0]).append('\n').append(field[1]).append('\n');
        }
        return builder.toString();
    }

    /** Timestamp(ISO 8601). 읽지 못하면 null. */
    public Instant time() {
        if (timestamp == null) {
            return null;
        }
        try {
            return OffsetDateTime.parse(timestamp.trim()).toInstant();
        } catch (DateTimeParseException e) {
            return null;
        }
    }

    /** TopicArn(arn:aws:sns:{리전}:{계정}:{이름})의 리전. 형식이 다르면 null. */
    public String topicRegion() {
        if (topicArn == null) {
            return null;
        }
        String[] parts = topicArn.split(":", -1);
        if (parts.length != 6 || !"arn".equals(parts[0]) || !"sns".equals(parts[2]) || parts[3].isEmpty()) {
            return null;
        }
        return parts[3];
    }

    /** 로그용. Message · Signature · Token · SubscribeURL(토큰 포함)은 넣지 않는다. */
    @Override
    public String toString() {
        return "SnsMessage[type=" + type + ", messageId=" + messageId + ", topicArn=" + topicArn
                + ", timestamp=" + timestamp + "]";
    }
}
