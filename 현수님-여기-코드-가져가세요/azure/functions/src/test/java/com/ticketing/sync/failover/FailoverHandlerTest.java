package com.ticketing.sync.failover;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.URI;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.logging.Handler;
import java.util.logging.LogRecord;
import java.util.logging.Logger;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** SNS 본문 한 건이 들어와 응답이 나가기까지. 서명은 테스트 키로 실제와 같이 만든다. */
class FailoverHandlerTest {

    private static final String SENT = "2026-12-18T07:00:05.123Z";
    private static final String ALARM = "ticket-alb-health";

    private final FailoverRunnerTest.MemoryStore store = new FailoverRunnerTest.MemoryStore();
    private final FailoverRunnerTest.MutableClock clock =
            new FailoverRunnerTest.MutableClock(Instant.parse("2026-12-18T07:01:00Z"));
    private final List<String> calls = new ArrayList<>();
    private final List<URI> confirmed = new ArrayList<>();
    private final List<String> logs = new ArrayList<>();
    private Exception stepFailure;
    private Logger log;

    private final FailoverRunner.Step step = new FailoverRunner.Step() {
        @Override
        public String name() {
            return "STOP_REPLICATION";
        }

        @Override
        public String run(Logger logger) throws Exception {
            calls.add("run");
            if (stepFailure != null) {
                throw stepFailure;
            }
            return "복제 해제";
        }

        @Override
        public String describe(Logger logger) {
            calls.add("describe");
            return "복제를 끊는다";
        }
    };

    @BeforeEach
    void setUp() {
        log = Logger.getAnonymousLogger();
        log.setUseParentHandlers(false);
        log.addHandler(new Handler() {
            @Override
            public void publish(LogRecord record) {
                logs.add(record.getMessage());
            }

            @Override
            public void flush() {
            }

            @Override
            public void close() {
            }
        });
    }

    private FailoverHandler handler(boolean dryRun) {
        return new FailoverHandler(
                new SnsSignatureVerifier(url -> SnsTestMessages.KEYS.getPublic()),
                new AlarmFilter(Set.of(SnsTestMessages.TOPIC), Set.of(), Duration.ofMinutes(60)),
                new FailoverRunner(store, List.of(step), Duration.ofMinutes(10), clock),
                confirmed::add,
                dryRun,
                clock);
    }

    private static String alarm(String state) {
        return SnsTestMessages.signedJson(
                SnsTestMessages.notification(SnsTestMessages.alarmMessage(ALARM, state), SENT));
    }

    @Test
    void dry_run이면_ALARM이_와도_실행하지_않고_계획만_돌려준다() {
        FailoverHandler.Response response = handler(true).handle(alarm("ALARM"), "run-1", log);

        assertEquals(200, response.status());
        assertTrue(response.body().startsWith("DRY_RUN"));
        assertEquals(List.of("describe"), calls);
        assertNull(store.json);
    }

    @Test
    void dry_run을_끄면_ALARM에서_한_번만_실행한다() {
        FailoverHandler handler = handler(false);

        FailoverHandler.Response first = handler.handle(alarm("ALARM"), "run-1", log);
        FailoverHandler.Response second = handler.handle(alarm("ALARM"), "run-2", log);

        assertEquals(200, first.status());
        assertTrue(first.body().startsWith("COMPLETED"));
        assertEquals(200, second.status());
        assertTrue(second.body().startsWith("ALREADY_COMPLETED"));
        assertEquals(List.of("run"), calls);
    }

    @Test
    void OK_알림은_무시한다() {
        FailoverHandler.Response response = handler(false).handle(alarm("OK"), "run-1", log);

        assertEquals(200, response.status());
        assertEquals("ignored: IGNORE_STATE", response.body());
        assertEquals(List.of(), calls);
        assertNull(store.json);
    }

    @Test
    void 서명이_틀리면_403이고_아무것도_하지_않는다() {
        Map<String, String> fields = SnsTestMessages.notification(SnsTestMessages.alarmMessage(ALARM, "OK"), SENT);
        String signature = SnsMessage.parse(SnsTestMessages.signedJson(fields)).signature();
        // OK 알림의 서명을 떼어 ALARM 본문에 붙였다
        fields.put("Message", SnsTestMessages.alarmMessage(ALARM, "ALARM"));
        fields.put("Signature", signature);

        FailoverHandler.Response response = handler(false).handle(SnsTestMessages.json(fields), "run-1", log);

        assertEquals(403, response.status());
        assertEquals(List.of(), calls);
        assertNull(store.json);
    }

    @Test
    void 허용하지_않은_토픽은_서명을_보기_전에_403이다() {
        Map<String, String> fields = SnsTestMessages.notification(SnsTestMessages.alarmMessage(ALARM, "ALARM"), SENT);
        fields.put("TopicArn", "arn:aws:sns:us-east-1:999999999999:attacker-topic");

        // 공격자가 자기 토픽으로 정상 서명한 메시지를 보낸 경우다. 서명은 맞지만 토픽이 다르다
        FailoverHandler.Response response = handler(false).handle(SnsTestMessages.signedJson(fields), "run-1", log);

        assertEquals(403, response.status());
        assertEquals(List.of(), calls);
    }

    @Test
    void SNS_본문이_아니면_400이다() {
        assertEquals(400, handler(false).handle("", "run-1", log).status());
        assertEquals(400, handler(false).handle("not json", "run-1", log).status());
        assertEquals(403, handler(false).handle("{}", "run-1", log).status());
    }

    @Test
    void 허용한_토픽의_구독_확인만_확정한다() {
        Map<String, String> fields = SnsTestMessages.subscriptionConfirmation(SENT);

        // dry-run 이어도 구독은 확정한다
        FailoverHandler.Response response = handler(true).handle(SnsTestMessages.signedJson(fields), "run-1", log);

        assertEquals(200, response.status());
        assertEquals(List.of(URI.create(fields.get("SubscribeURL"))), confirmed);

        confirmed.clear();
        fields.put("TopicArn", "arn:aws:sns:us-east-1:999999999999:attacker-topic");
        assertEquals(403, handler(true).handle(SnsTestMessages.signedJson(fields), "run-1", log).status());
        assertEquals(List.of(), confirmed);
    }

    @Test
    void SubscribeURL이_SNS_주소가_아니면_부르지_않는다() {
        Map<String, String> fields = SnsTestMessages.subscriptionConfirmation(SENT);
        fields.put("SubscribeURL", "https://attacker.example/?Action=ConfirmSubscription");

        assertEquals(403, handler(true).handle(SnsTestMessages.signedJson(fields), "run-1", log).status());
        assertEquals(List.of(), confirmed);
    }

    @Test
    void 구독_해지_확인은_기록만_한다() {
        Map<String, String> fields = SnsTestMessages.subscriptionConfirmation(SENT);
        fields.put("Type", "UnsubscribeConfirmation");

        FailoverHandler.Response response = handler(false).handle(SnsTestMessages.signedJson(fields), "run-1", log);

        assertEquals(200, response.status());
        assertEquals(List.of(), confirmed);
        assertEquals(List.of(), calls);
    }

    @Test
    void 단계가_실패하면_500으로_답해_SNS가_다시_보내게_하고_재시도가_잇는다() {
        FailoverHandler handler = handler(false);
        stepFailure = new IllegalStateException("connect timed out");

        assertEquals(500, handler.handle(alarm("ALARM"), "run-1", log).status());

        stepFailure = null;
        FailoverHandler.Response retry = handler.handle(alarm("ALARM"), "run-2", log);
        assertEquals(200, retry.status());
        assertTrue(retry.body().startsWith("COMPLETED"));
        assertEquals(List.of("run", "run"), calls);
    }

    @Test
    void 다른_호출이_실행_중이면_503으로_답한다() {
        FailoverState state = FailoverState.start(List.of("STOP_REPLICATION"),
                new AlarmFilter.Alarm(ALARM, "ALARM", "OK", null, null), "m-0", clock.instant());
        state.step("STOP_REPLICATION").running("run-1", clock.instant());
        store.createIfAbsent(state.toJson());

        assertEquals(503, handler(false).handle(alarm("ALARM"), "run-2", log).status());
        assertEquals(List.of(), calls);
    }

    @Test
    void 로그에_본문과_서명과_토큰이_없다() {
        handler(false).handle(alarm("ALARM"), "run-1", log);
        Map<String, String> confirmation = SnsTestMessages.subscriptionConfirmation(SENT);
        handler(false).handle(SnsTestMessages.signedJson(confirmation), "run-2", log);

        assertTrue(logs.size() > 3);
        assertTrue(logs.stream().noneMatch(line -> line.contains(confirmation.get("Token"))
                || line.contains("NewStateReason") || line.contains("Signature\":")));
    }
}
