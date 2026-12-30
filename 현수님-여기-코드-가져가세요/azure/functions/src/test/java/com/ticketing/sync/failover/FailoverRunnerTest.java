package com.ticketing.sync.failover;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.ticketing.sync.failover.FailoverRunner.Outcome;
import com.ticketing.sync.failover.FailoverState.StepStatus;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.logging.Logger;
import org.junit.jupiter.api.Test;

class FailoverRunnerTest {

    private static final AlarmFilter.Alarm ALARM =
            new AlarmFilter.Alarm("ticket-alb-health", "ALARM", "OK", "2026-12-18T07:00:00.000+0000", "us-east-1");
    private static final Duration STALE = Duration.ofMinutes(10);

    private final Logger log = quietLogger();
    private final MemoryStore store = new MemoryStore();
    private final MutableClock clock = new MutableClock(Instant.parse("2026-12-18T07:01:00Z"));
    private final List<String> calls = new ArrayList<>();
    private final FakeStep replication = new FakeStep("STOP_REPLICATION");
    private final FakeStep argocd = new FakeStep("SWITCH_ARGOCD");
    private final FailoverRunner runner = new FailoverRunner(store, List.of(replication, argocd), STALE, clock);

    @Test
    void 처음_호출은_순서대로_실행하고_단계_결과를_기록한다() {
        FailoverRunner.Report report = runner.run(ALARM, "m-1", "run-1", log);

        assertEquals(Outcome.COMPLETED, report.outcome());
        assertEquals(List.of("STOP_REPLICATION", "SWITCH_ARGOCD"), calls);

        FailoverState state = store.state();
        assertEquals(FailoverState.Status.COMPLETED, state.status());
        assertEquals("ticket-alb-health", state.alarmName());
        assertEquals("m-1", state.messageId());
        assertEquals(StepStatus.DONE, state.step("STOP_REPLICATION").status());
        assertEquals("STOP_REPLICATION 결과", state.step("STOP_REPLICATION").detail());
        assertEquals(1, state.step("SWITCH_ARGOCD").attempts());
        assertEquals("run-1", state.step("SWITCH_ARGOCD").owner());
    }

    @Test
    void 끝난_뒤에_다시_온_경보는_아무것도_실행하지_않는다() {
        runner.run(ALARM, "m-1", "run-1", log);
        calls.clear();

        // 경보가 OK -> ALARM 으로 다시 흔들렸다
        assertEquals(Outcome.ALREADY_COMPLETED, runner.run(ALARM, "m-2", "run-2", log).outcome());
        assertEquals(Outcome.ALREADY_COMPLETED, runner.run(ALARM, "m-3", "run-3", log).outcome());

        assertEquals(List.of(), calls);
        assertEquals("m-1", store.state().messageId());
    }

    @Test
    void 실패한_단계는_기록하고_다음_호출이_그_단계부터_잇는다() {
        argocd.failure = new IllegalStateException("AKS API PATCH -> HTTP 403");

        FailoverRunner.StepFailedException e = assertThrows(FailoverRunner.StepFailedException.class,
                () -> runner.run(ALARM, "m-1", "run-1", log));
        assertTrue(e.getMessage().contains("SWITCH_ARGOCD"));
        assertEquals(FailoverState.Status.IN_PROGRESS, store.state().status());
        assertEquals(StepStatus.DONE, store.state().step("STOP_REPLICATION").status());
        assertEquals(StepStatus.FAILED, store.state().step("SWITCH_ARGOCD").status());
        assertTrue(store.state().step("SWITCH_ARGOCD").detail().contains("403"));

        // SNS 재시도: 끝난 1단계는 다시 하지 않는다
        argocd.failure = null;
        calls.clear();
        assertEquals(Outcome.COMPLETED, runner.run(ALARM, "m-1", "run-2", log).outcome());
        assertEquals(List.of("SWITCH_ARGOCD"), calls);
        assertEquals(2, store.state().step("SWITCH_ARGOCD").attempts());
        assertEquals(1, store.state().step("STOP_REPLICATION").attempts());
    }

    @Test
    void 첫_단계가_실패하면_다음_단계로_가지_않는다() {
        replication.failure = new IllegalStateException("connect timed out");

        assertThrows(FailoverRunner.StepFailedException.class, () -> runner.run(ALARM, "m-1", "run-1", log));

        // 복제를 끊지 못했는데 앱을 올리면 데이터가 갈라진다
        assertEquals(List.of("STOP_REPLICATION"), calls);
        assertEquals(StepStatus.PENDING, store.state().step("SWITCH_ARGOCD").status());
    }

    @Test
    void 다른_호출이_실행_중인_단계는_건드리지_않는다() {
        // run-1 이 1단계를 잡은 채 실행 중이다
        FailoverState state = FailoverState.start(List.of("STOP_REPLICATION", "SWITCH_ARGOCD"), ALARM, "m-1", clock.instant());
        state.step("STOP_REPLICATION").running("run-1", clock.instant());
        store.createIfAbsent(state.toJson());

        clock.advance(Duration.ofMinutes(9));
        assertEquals(Outcome.IN_PROGRESS_ELSEWHERE, runner.run(ALARM, "m-1", "run-2", log).outcome());
        assertEquals(List.of(), calls);
        assertEquals("run-1", store.state().step("STOP_REPLICATION").owner());
    }

    @Test
    void 오래_멈춘_단계는_넘겨받아_다시_실행한다() {
        FailoverState state = FailoverState.start(List.of("STOP_REPLICATION", "SWITCH_ARGOCD"), ALARM, "m-1", clock.instant());
        state.step("STOP_REPLICATION").running("run-1", clock.instant());
        store.createIfAbsent(state.toJson());

        // run-1 이 죽었다(함수 인스턴스가 내려감)
        clock.advance(STALE.plusSeconds(1));
        assertEquals(Outcome.COMPLETED, runner.run(ALARM, "m-1", "run-2", log).outcome());
        assertEquals(List.of("STOP_REPLICATION", "SWITCH_ARGOCD"), calls);
        assertEquals(2, store.state().step("STOP_REPLICATION").attempts());
        assertEquals("run-2", store.state().step("STOP_REPLICATION").owner());
    }

    @Test
    void 동시에_온_두_호출_가운데_하나만_단계를_잡는다() {
        // run-2 가 마커를 읽은 직후 run-1 이 먼저 단계를 잡았다(ETag 가 바뀐다)
        store.beforeReplace = () -> {
            store.beforeReplace = null;
            FailoverState other = store.state();
            other.step("STOP_REPLICATION").running("run-1", clock.instant());
            store.forceWrite(other.toJson());
        };
        FailoverState state = FailoverState.start(List.of("STOP_REPLICATION", "SWITCH_ARGOCD"), ALARM, "m-1", clock.instant());
        store.createIfAbsent(state.toJson());

        assertEquals(Outcome.IN_PROGRESS_ELSEWHERE, runner.run(ALARM, "m-1", "run-2", log).outcome());
        assertEquals(List.of(), calls);
        assertEquals("run-1", store.state().step("STOP_REPLICATION").owner());
    }

    @Test
    void 마커를_만드는_경쟁에서_지면_먼저_만든_기록을_따른다() {
        // load 는 없음을 돌려줬지만 만들려는 순간 다른 호출이 먼저 만들었고, 그 호출이 1단계를 실행 중이다
        store.beforeCreate = () -> {
            store.beforeCreate = null;
            FailoverState other = FailoverState.start(List.of("STOP_REPLICATION", "SWITCH_ARGOCD"), ALARM, "m-0", clock.instant());
            other.step("STOP_REPLICATION").running("run-1", clock.instant());
            store.forceWrite(other.toJson());
        };

        assertEquals(Outcome.IN_PROGRESS_ELSEWHERE, runner.run(ALARM, "m-1", "run-2", log).outcome());
        assertEquals(List.of(), calls);
        assertEquals("m-0", store.state().messageId());
    }

    @Test
    void dry_run은_마커를_만들지_않고_실행도_하지_않는다() {
        FailoverRunner.Report report = runner.dryRun(log);

        assertEquals(Outcome.DRY_RUN, report.outcome());
        assertEquals(List.of("describe:STOP_REPLICATION", "describe:SWITCH_ARGOCD"), calls);
        assertNull(store.json);
        assertEquals(0, store.writes);
        assertTrue(report.steps().get("STOP_REPLICATION").contains("PENDING"));
        assertTrue(report.steps().get("STOP_REPLICATION").contains("STOP_REPLICATION 계획"));
    }

    @Test
    void dry_run은_확인_실패도_결과로_돌려주고_기존_마커를_바꾸지_않는다() {
        runner.run(ALARM, "m-1", "run-1", log);
        int writes = store.writes;
        String before = store.json;
        argocd.failure = new IllegalStateException("앱 설정이 없다: AKS_API_SERVER");

        FailoverRunner.Report report = runner.dryRun(log);

        assertTrue(report.steps().get("STOP_REPLICATION").contains("DONE"));
        assertTrue(report.steps().get("SWITCH_ARGOCD").contains("확인 실패"));
        assertEquals(writes, store.writes);
        assertEquals(before, store.json);
    }

    @Test
    void 읽을_수_없는_마커를_없는_것으로_보고_다시_실행하지_않는다() {
        store.forceWrite("{broken");

        assertThrows(IllegalStateException.class, () -> runner.run(ALARM, "m-1", "run-1", log));
        assertEquals(List.of(), calls);
    }

    @Test
    void 기록은_JSON으로_왕복한다() {
        FailoverState state = FailoverState.start(List.of("A", "B"), ALARM, "m-1", clock.instant());
        state.step("A").running("run-1", clock.instant());
        state.step("A").finished(StepStatus.DONE, clock.instant(), "gtid_executed=uuid:1-10 \"quoted\"");

        FailoverState copy = FailoverState.fromJson(state.toJson());

        assertEquals(state.toJson(), copy.toJson());
        assertEquals(List.of("A", "B"), List.copyOf(copy.steps().keySet()));
        assertEquals("gtid_executed=uuid:1-10 \"quoted\"", copy.step("A").detail());
        assertNotNull(copy.step("A").finishedAt());
        assertEquals(StepStatus.PENDING, copy.step("B").status());
    }

    @Test
    void 예외_요약은_한_줄로_자른다() {
        String summary = FailoverRunner.summary(new IllegalStateException("line1\nline2 " + "x".repeat(400)));

        assertFalse(summary.contains("\n"));
        assertTrue(summary.startsWith("IllegalStateException: line1 line2"));
        assertTrue(summary.length() < 340);
    }

    private static Logger quietLogger() {
        Logger logger = Logger.getAnonymousLogger();
        logger.setUseParentHandlers(false);
        return logger;
    }

    private final class FakeStep implements FailoverRunner.Step {
        private final String name;
        Exception failure;

        FakeStep(String name) {
            this.name = name;
        }

        @Override
        public String name() {
            return name;
        }

        @Override
        public String run(Logger logger) throws Exception {
            calls.add(name);
            if (failure != null) {
                throw failure;
            }
            return name + " 결과";
        }

        @Override
        public String describe(Logger logger) throws Exception {
            calls.add("describe:" + name);
            if (failure != null) {
                throw failure;
            }
            return name + " 계획";
        }
    }

    /** ETag 조건을 지키는 메모리 저장소. Blob의 If-None-Match: * · If-Match 와 같은 동작이다. */
    static final class MemoryStore implements FailoverRunner.StateStore {
        String json;
        int version;
        int writes;
        Runnable beforeCreate;
        Runnable beforeReplace;

        FailoverState state() {
            return FailoverState.fromJson(json);
        }

        void forceWrite(String value) {
            json = value;
            version++;
        }

        @Override
        public Optional<FailoverRunner.Snapshot> load() {
            return json == null ? Optional.empty() : Optional.of(new FailoverRunner.Snapshot(json, "v" + version));
        }

        @Override
        public Optional<String> createIfAbsent(String value) {
            if (beforeCreate != null) {
                beforeCreate.run();
            }
            if (json != null) {
                return Optional.empty();
            }
            json = value;
            version++;
            writes++;
            return Optional.of("v" + version);
        }

        @Override
        public Optional<String> replaceIfMatch(String value, String etag) {
            if (beforeReplace != null) {
                beforeReplace.run();
            }
            if (json == null || !("v" + version).equals(etag)) {
                return Optional.empty();
            }
            json = value;
            version++;
            writes++;
            return Optional.of("v" + version);
        }
    }

    static final class MutableClock extends Clock {
        private Instant now;

        MutableClock(Instant now) {
            this.now = now;
        }

        void advance(Duration duration) {
            now = now.plus(duration);
        }

        @Override
        public Instant instant() {
            return now;
        }

        @Override
        public ZoneOffset getZone() {
            return ZoneOffset.UTC;
        }

        @Override
        public Clock withZone(java.time.ZoneId zone) {
            return this;
        }
    }
}
