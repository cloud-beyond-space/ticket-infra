package com.ticketing.sync.failover;

import com.azure.json.JsonProviders;
import com.azure.json.JsonReader;
import java.io.IOException;
import java.time.Duration;
import java.time.Instant;
import java.util.Map;
import java.util.Set;

/**
 * 검증이 끝난 SNS 알림 가운데 "장애 전환을 시작할 것"만 고른다.
 *
 *  - 허용한 토픽(FAILOVER_SNS_TOPIC_ARNS)의 알림만 받는다
 *  - 본문이 CloudWatch 경보 JSON이고 NewStateValue 가 ALARM 일 때만 전환한다.
 *    OK · INSUFFICIENT_DATA 는 무시한다(자동 복귀 없음. 복귀는 사람이 runbook으로 한다)
 *  - 경보 이름 목록(FAILOVER_ALARM_NAMES)을 주면 그 경보만 받는다
 *  - 오래된 알림은 버린다(서명은 재전송을 막지 못한다)
 */
public final class AlarmFilter {

    public enum Decision {
        FAILOVER, IGNORE_TOPIC, IGNORE_NOT_ALARM_MESSAGE, IGNORE_STATE, IGNORE_ALARM_NAME, IGNORE_STALE
    }

    /** 전환을 일으킨 경보. 전환 기록(마커)에 남긴다. */
    public record Alarm(String name, String state, String previousState, String stateChangeTime, String region) {
    }

    public record Result(Decision decision, Alarm alarm, String reason) {
        public boolean failover() {
            return decision == Decision.FAILOVER;
        }
    }

    static final String STATE_ALARM = "ALARM";

    private final Set<String> topicArns;
    private final Set<String> alarmNames;
    private final Duration maxAge;

    /**
     * @param topicArns  허용할 토픽 ARN. 비어 있으면 아무것도 받지 않는다
     * @param alarmNames 허용할 경보 이름. 비어 있으면 토픽의 모든 경보를 받는다
     * @param maxAge     SNS Timestamp 기준 허용 시간
     */
    public AlarmFilter(Set<String> topicArns, Set<String> alarmNames, Duration maxAge) {
        this.topicArns = Set.copyOf(topicArns);
        this.alarmNames = Set.copyOf(alarmNames);
        this.maxAge = maxAge;
    }

    public boolean topicAllowed(String topicArn) {
        return topicArn != null && topicArns.contains(topicArn);
    }

    public Result evaluate(SnsMessage message, Instant now) {
        if (!topicAllowed(message.topicArn())) {
            return ignore(Decision.IGNORE_TOPIC, null, "허용하지 않은 토픽");
        }

        Alarm alarm = parseAlarm(message.message());
        if (alarm == null) {
            return ignore(Decision.IGNORE_NOT_ALARM_MESSAGE, null, "CloudWatch 경보 형식이 아님");
        }
        if (!STATE_ALARM.equals(alarm.state())) {
            return ignore(Decision.IGNORE_STATE, alarm, "상태 " + alarm.state());
        }
        if (!alarmNames.isEmpty() && !alarmNames.contains(alarm.name())) {
            return ignore(Decision.IGNORE_ALARM_NAME, alarm, "허용하지 않은 경보 " + alarm.name());
        }

        Instant sent = message.time();
        if (sent == null || sent.isBefore(now.minus(maxAge)) || sent.isAfter(now.plus(Duration.ofMinutes(5)))) {
            return ignore(Decision.IGNORE_STALE, alarm, "Timestamp 가 허용 범위 밖 " + message.timestamp());
        }
        return new Result(Decision.FAILOVER, alarm, "경보 " + alarm.name() + " = ALARM");
    }

    private static Result ignore(Decision decision, Alarm alarm, String reason) {
        return new Result(decision, alarm, reason);
    }

    /** CloudWatch 경보가 SNS로 보내는 Message(JSON 문자열). 경보 형식이 아니면 null. */
    @SuppressWarnings("unchecked")
    static Alarm parseAlarm(String message) {
        if (message == null || message.isBlank() || !message.trim().startsWith("{")) {
            return null;
        }
        Object root;
        try (JsonReader reader = JsonProviders.createReader(message)) {
            root = reader.readUntyped();
        } catch (IOException | RuntimeException e) {
            return null;
        }
        if (!(root instanceof Map)) {
            return null;
        }
        Map<String, Object> map = (Map<String, Object>) root;
        Object name = map.get("AlarmName");
        Object state = map.get("NewStateValue");
        if (!(name instanceof String) || !(state instanceof String)) {
            return null;
        }
        return new Alarm(
                (String) name,
                (String) state,
                text(map.get("OldStateValue")),
                text(map.get("StateChangeTime")),
                text(map.get("Region")));
    }

    private static String text(Object value) {
        return value == null ? null : String.valueOf(value);
    }
}
