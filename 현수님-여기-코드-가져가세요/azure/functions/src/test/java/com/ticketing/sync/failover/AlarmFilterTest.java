package com.ticketing.sync.failover;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.ticketing.sync.failover.AlarmFilter.Decision;
import java.time.Duration;
import java.time.Instant;
import java.util.Map;
import java.util.Set;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class AlarmFilterTest {

    private static final Instant NOW = Instant.parse("2026-12-18T07:01:00Z");
    private static final String SENT = "2026-12-18T07:00:05.123Z";
    private static final String ALARM = "ticket-alb-health";

    private final AlarmFilter filter = new AlarmFilter(Set.of(SnsTestMessages.TOPIC), Set.of(), Duration.ofMinutes(60));

    private static SnsMessage notification(String message, String timestamp) {
        return SnsMessage.parse(SnsTestMessages.json(SnsTestMessages.notification(message, timestamp)));
    }

    @Test
    void ALARM_상태면_전환한다() {
        AlarmFilter.Result result = filter.evaluate(notification(SnsTestMessages.alarmMessage(ALARM, "ALARM"), SENT), NOW);

        assertTrue(result.failover());
        assertEquals(ALARM, result.alarm().name());
        assertEquals("OK", result.alarm().previousState());
        assertEquals("2026-12-18T07:00:00.000+0000", result.alarm().stateChangeTime());
    }

    @ParameterizedTest
    @ValueSource(strings = {"OK", "INSUFFICIENT_DATA", "alarm", ""})
    void ALARM이_아닌_상태는_무시한다_자동_복귀_없음(String state) {
        AlarmFilter.Result result = filter.evaluate(notification(SnsTestMessages.alarmMessage(ALARM, state), SENT), NOW);

        assertEquals(Decision.IGNORE_STATE, result.decision());
        assertFalse(result.failover());
    }

    @Test
    void 허용하지_않은_토픽은_무시한다() {
        Map<String, String> fields = SnsTestMessages.notification(SnsTestMessages.alarmMessage(ALARM, "ALARM"), SENT);
        fields.put("TopicArn", "arn:aws:sns:us-east-1:111122223333:other-topic");

        assertEquals(Decision.IGNORE_TOPIC,
                filter.evaluate(SnsMessage.parse(SnsTestMessages.json(fields)), NOW).decision());
    }

    @Test
    void 토픽_목록이_비어_있으면_아무것도_받지_않는다() {
        AlarmFilter empty = new AlarmFilter(Set.of(), Set.of(), Duration.ofMinutes(60));

        assertFalse(empty.topicAllowed(SnsTestMessages.TOPIC));
        assertFalse(empty.topicAllowed(null));
        assertEquals(Decision.IGNORE_TOPIC,
                empty.evaluate(notification(SnsTestMessages.alarmMessage(ALARM, "ALARM"), SENT), NOW).decision());
    }

    @ParameterizedTest
    @ValueSource(strings = {
            "plain text",
            "{not json",
            "[1,2]",
            "{\"hello\":\"world\"}",
            "{\"AlarmName\":\"x\"}",
            "{\"AlarmName\":\"x\",\"NewStateValue\":1}",
    })
    void 경보_형식이_아닌_본문은_무시한다(String message) {
        assertEquals(Decision.IGNORE_NOT_ALARM_MESSAGE, filter.evaluate(notification(message, SENT), NOW).decision());
        assertNull(AlarmFilter.parseAlarm(message));
    }

    @Test
    void 경보_이름_목록을_주면_그_경보만_받는다() {
        AlarmFilter named = new AlarmFilter(Set.of(SnsTestMessages.TOPIC), Set.of(ALARM), Duration.ofMinutes(60));

        assertTrue(named.evaluate(notification(SnsTestMessages.alarmMessage(ALARM, "ALARM"), SENT), NOW).failover());
        assertEquals(Decision.IGNORE_ALARM_NAME,
                named.evaluate(notification(SnsTestMessages.alarmMessage("rds-cpu-high", "ALARM"), SENT), NOW).decision());
    }

    @Test
    void 오래됐거나_미래이거나_시각이_없는_알림은_무시한다() {
        String alarm = SnsTestMessages.alarmMessage(ALARM, "ALARM");

        assertEquals(Decision.IGNORE_STALE, filter.evaluate(notification(alarm, "2026-12-18T06:00:59Z"), NOW).decision());
        assertTrue(filter.evaluate(notification(alarm, "2026-12-18T06:01:01Z"), NOW).failover());
        assertEquals(Decision.IGNORE_STALE, filter.evaluate(notification(alarm, "2026-12-18T07:07:00Z"), NOW).decision());
        assertEquals(Decision.IGNORE_STALE, filter.evaluate(notification(alarm, "yesterday"), NOW).decision());
    }
}
