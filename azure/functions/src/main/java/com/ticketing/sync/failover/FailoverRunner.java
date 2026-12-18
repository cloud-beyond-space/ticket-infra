package com.ticketing.sync.failover;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.logging.Logger;

/**
 * 장애 전환을 "한 번만" 실행한다. SDK와 떨어뜨려 두어 단위 테스트로 검증한다.
 *
 * 잠금과 기록은 Blob 하나(마커)다
 *  1) 마커가 없으면 "없을 때만 만들기"로 만든다. 동시에 온 호출 가운데 하나만 성공한다
 *  2) 단계를 시작하기 전에 RUNNING 으로 고쳐 쓴다(읽을 때의 ETag와 같을 때만). 실패한 호출은 물러난다
 *  3) 단계가 끝나면 DONE · FAILED 와 결과를 적는다
 *  4) 마커가 COMPLETED 면 아무것도 하지 않는다. 경보가 흔들려 ALARM 이 다시 와도 다시 실행하지 않는다
 *
 * 다시 온 호출은 DONE 단계를 건너뛰고 이어서 한다. RUNNING 인 채로 오래 멈춘 단계(함수가 죽음)는 넘겨받는다.
 * 단계 자체도 멱등이어야 한다(이미 끊긴 복제 · 이미 바뀐 경로는 그대로 성공). DONE 을 적다가 죽어도 다시 해서 안전하다.
 */
public final class FailoverRunner {

    public enum Outcome {
        /** 이번 호출이 남은 단계를 모두 끝냈다 */
        COMPLETED,
        /** 이전에 이미 끝났다. 아무것도 하지 않았다 */
        ALREADY_COMPLETED,
        /** 다른 호출이 실행 중이다. 아무것도 하지 않았다 */
        IN_PROGRESS_ELSEWHERE,
        /** dry-run. 무엇을 할지만 적었다 */
        DRY_RUN
    }

    /** 마커 저장소. etag 는 "읽은 뒤 바뀌지 않았을 때만 쓰기"에 쓴다. */
    public interface StateStore {
        Optional<Snapshot> load();

        /** 없을 때만 만든다. 이미 있으면 empty. */
        Optional<String> createIfAbsent(String json);

        /** etag 가 같을 때만 덮어쓴다. 그 사이 바뀌었으면 empty. */
        Optional<String> replaceIfMatch(String json, String etag);
    }

    public record Snapshot(String json, String etag) {
    }

    /** 단계 하나. run 은 멱등이어야 하고, 반환값(사람이 읽는 결과)은 마커에 남는다. 비밀 값을 넣지 않는다. */
    public interface Step {
        String name();

        String run(Logger log) throws Exception;

        /** dry-run 에서 부른다. 읽기만 하고 "지금 실행하면 무엇을 할지"를 돌려준다. */
        String describe(Logger log) throws Exception;
    }

    public static final class StepFailedException extends RuntimeException {
        private static final long serialVersionUID = 1L;

        public StepFailedException(String step, Throwable cause) {
            super("장애 전환 단계 실패: " + step, cause);
        }
    }

    public record Report(Outcome outcome, Map<String, String> steps) {
    }

    private final StateStore store;
    private final List<Step> steps;
    private final Duration staleAfter;
    private final Clock clock;

    /**
     * @param steps      실행 순서대로. 앞 단계가 DONE 이어야 다음으로 간다(복제를 끊기 전에 앱을 올리지 않는다)
     * @param staleAfter RUNNING 인 단계를 이 시간이 지나면 죽은 것으로 보고 넘겨받는다
     */
    public FailoverRunner(StateStore store, List<Step> steps, Duration staleAfter, Clock clock) {
        this.store = store;
        this.steps = List.copyOf(steps);
        this.staleAfter = staleAfter;
        this.clock = clock;
    }

    /** dry-run: 마커를 만들지도 고치지도 않는다. 각 단계의 describe 만 부른다. */
    public Report dryRun(Logger log) {
        Map<String, String> result = new LinkedHashMap<>();
        Optional<Snapshot> snapshot = store.load();
        FailoverState state = snapshot.map(s -> FailoverState.fromJson(s.json())).orElse(null);
        log.info(() -> "[dry-run] 전환 기록: "
                + (state == null ? "없음(실행하면 새로 만든다)" : state.status() + " 생성 " + state.createdAt()));

        for (Step step : steps) {
            String recorded = state == null ? "PENDING" : state.step(step.name()).status().name();
            String text;
            try {
                text = step.describe(log);
            } catch (Exception e) {
                // dry-run 은 연결 · 권한이 준비됐는지 보는 용도이기도 하다. 실패도 결과로 돌려준다
                text = "확인 실패: " + summary(e);
            }
            String line = "기록 " + recorded + " / " + text;
            result.put(step.name(), line);
            log.info(() -> "[dry-run] " + step.name() + ": " + line);
        }
        return new Report(Outcome.DRY_RUN, result);
    }

    public Report run(AlarmFilter.Alarm alarm, String messageId, String runId, Logger log) {
        List<String> names = new ArrayList<>();
        for (Step step : steps) {
            names.add(step.name());
        }

        FailoverState state;
        String etag;
        Optional<Snapshot> loaded = store.load();
        if (loaded.isEmpty()) {
            FailoverState created = FailoverState.start(names, alarm, messageId, clock.instant());
            Optional<String> createdEtag = store.createIfAbsent(created.toJson());
            if (createdEtag.isPresent()) {
                log.info(() -> "전환 기록을 만들었다. 경보=" + created.alarmName() + " messageId=" + messageId);
                state = created;
                etag = createdEtag.get();
            } else {
                // 동시에 온 다른 호출이 먼저 만들었다
                Snapshot other = store.load().orElseThrow(
                        () -> new IllegalStateException("전환 기록을 만들지도 읽지도 못했다"));
                state = FailoverState.fromJson(other.json());
                etag = other.etag();
            }
        } else {
            state = FailoverState.fromJson(loaded.get().json());
            etag = loaded.get().etag();
        }

        if (state.status() == FailoverState.Status.COMPLETED) {
            log.info(() -> "건너뜀(이미 전환이 끝났다). 기록 생성 " + state.createdAt());
            return new Report(Outcome.ALREADY_COMPLETED, summarize(state));
        }

        for (Step step : steps) {
            FailoverState.Step record = state.step(step.name());
            if (record.status() == FailoverState.StepStatus.DONE) {
                log.info(() -> "건너뜀(이미 끝난 단계): " + step.name());
                continue;
            }
            Instant now = clock.instant();
            if (record.status() == FailoverState.StepStatus.RUNNING && !runId.equals(record.owner())
                    && record.startedAt() != null && record.startedAt().plus(staleAfter).isAfter(now)) {
                log.info(() -> "건너뜀(다른 호출이 실행 중): " + step.name() + " 시작 " + record.startedAt());
                return new Report(Outcome.IN_PROGRESS_ELSEWHERE, summarize(state));
            }

            // 단계를 잡는다. 그 사이 다른 호출이 마커를 고쳤으면 물러난다
            record.running(runId, now);
            Optional<String> claimed = store.replaceIfMatch(state.toJson(), etag);
            if (claimed.isEmpty()) {
                log.info(() -> "건너뜀(다른 호출이 먼저 잡았다): " + step.name());
                return new Report(Outcome.IN_PROGRESS_ELSEWHERE, Map.of());
            }
            etag = claimed.get();

            log.info(() -> "단계 시작: " + step.name() + " (시도 " + record.attempts() + ")");
            String detail;
            try {
                detail = step.run(log);
            } catch (Exception e) {
                record.finished(FailoverState.StepStatus.FAILED, clock.instant(), summary(e));
                // 기록에 실패해도 원래 오류를 던진다. RUNNING 으로 남으면 staleAfter 뒤에 다시 잡을 수 있다
                store.replaceIfMatch(state.toJson(), etag);
                throw new StepFailedException(step.name(), e);
            }

            record.finished(FailoverState.StepStatus.DONE, clock.instant(), detail);
            Optional<String> saved = store.replaceIfMatch(state.toJson(), etag);
            if (saved.isEmpty()) {
                // 잡은 뒤에는 다른 호출이 고칠 수 없다. 사람이 마커를 건드린 경우다
                throw new IllegalStateException("전환 기록이 실행 도중 바뀌었다: " + step.name());
            }
            etag = saved.get();
            log.info(() -> "단계 끝: " + step.name() + " -> " + detail);
        }

        state.completed(clock.instant());
        if (store.replaceIfMatch(state.toJson(), etag).isEmpty()) {
            throw new IllegalStateException("전환 기록이 실행 도중 바뀌었다: 완료 기록");
        }
        log.info(() -> "장애 전환 단계를 모두 끝냈다");
        return new Report(Outcome.COMPLETED, summarize(state));
    }

    private static Map<String, String> summarize(FailoverState state) {
        Map<String, String> result = new LinkedHashMap<>();
        state.steps().forEach((name, step) ->
                result.put(name, step.status() + (step.detail() == null ? "" : " / " + step.detail())));
        return result;
    }

    /** 예외를 마커 · 응답에 남길 한 줄로. 접속 문자열 같은 값이 섞이지 않게 길이를 자르고 줄바꿈을 없앤다. */
    static String summary(Throwable e) {
        String message = e.getMessage() == null ? "" : e.getMessage().replaceAll("\\s+", " ");
        if (message.length() > 300) {
            message = message.substring(0, 300) + "…";
        }
        return e.getClass().getSimpleName() + (message.isEmpty() ? "" : ": " + message);
    }
}
