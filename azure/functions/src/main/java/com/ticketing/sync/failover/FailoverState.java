package com.ticketing.sync.failover;

import com.azure.json.JsonProviders;
import com.azure.json.JsonReader;
import com.azure.json.JsonWriter;
import java.io.IOException;
import java.io.StringWriter;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * 장애 전환 기록(마커). Blob 하나에 JSON으로 둔다. 이 Blob이 있으면 전환이 이미 시작된 것이다.
 * 단계마다 결과를 적어, 중간에 끊긴 실행을 다음 호출이 이어서 한다. 비밀 값은 넣지 않는다.
 */
public final class FailoverState {

    public enum Status {
        IN_PROGRESS, COMPLETED
    }

    public enum StepStatus {
        PENDING, RUNNING, DONE, FAILED
    }

    /** 단계 하나의 기록. detail 은 사람이 읽는 결과(예: 끊은 시점의 gtid_executed). */
    public static final class Step {
        private StepStatus status = StepStatus.PENDING;
        private int attempts;
        private String owner;
        private Instant startedAt;
        private Instant finishedAt;
        private String detail;

        public StepStatus status() {
            return status;
        }

        public int attempts() {
            return attempts;
        }

        public String owner() {
            return owner;
        }

        public Instant startedAt() {
            return startedAt;
        }

        public Instant finishedAt() {
            return finishedAt;
        }

        public String detail() {
            return detail;
        }

        void running(String runId, Instant now) {
            status = StepStatus.RUNNING;
            attempts++;
            owner = runId;
            startedAt = now;
            finishedAt = null;
            detail = null;
        }

        void finished(StepStatus result, Instant now, String text) {
            status = result;
            finishedAt = now;
            detail = text;
        }
    }

    private Status status = Status.IN_PROGRESS;
    private Instant createdAt;
    private Instant completedAt;
    private String alarmName;
    private String alarmStateChangeTime;
    private String messageId;
    private final Map<String, Step> steps = new LinkedHashMap<>();

    private FailoverState() {
    }

    /** 새 기록. 단계는 실행 순서대로 준다. */
    public static FailoverState start(List<String> stepNames, AlarmFilter.Alarm alarm, String messageId, Instant now) {
        FailoverState state = new FailoverState();
        state.createdAt = now;
        state.alarmName = alarm == null ? null : alarm.name();
        state.alarmStateChangeTime = alarm == null ? null : alarm.stateChangeTime();
        state.messageId = messageId;
        for (String name : stepNames) {
            state.steps.put(name, new Step());
        }
        return state;
    }

    public Status status() {
        return status;
    }

    public Instant createdAt() {
        return createdAt;
    }

    public String alarmName() {
        return alarmName;
    }

    public String messageId() {
        return messageId;
    }

    public Map<String, Step> steps() {
        return steps;
    }

    /** 기록에 없는 단계(코드에 새로 생긴 단계)는 PENDING으로 넣는다. */
    public Step step(String name) {
        return steps.computeIfAbsent(name, key -> new Step());
    }

    void completed(Instant now) {
        status = Status.COMPLETED;
        completedAt = now;
    }

    public String toJson() {
        StringWriter out = new StringWriter();
        try (JsonWriter writer = JsonProviders.createWriter(out)) {
            writer.writeStartObject();
            writer.writeStringField("status", status.name());
            writer.writeStringField("createdAt", text(createdAt));
            writer.writeStringField("completedAt", text(completedAt));
            writer.writeStartObject("trigger");
            writer.writeStringField("alarmName", alarmName);
            writer.writeStringField("alarmStateChangeTime", alarmStateChangeTime);
            writer.writeStringField("messageId", messageId);
            writer.writeEndObject();
            writer.writeStartArray("steps");
            for (Map.Entry<String, Step> entry : steps.entrySet()) {
                Step step = entry.getValue();
                writer.writeStartObject();
                writer.writeStringField("name", entry.getKey());
                writer.writeStringField("status", step.status.name());
                writer.writeIntField("attempts", step.attempts);
                writer.writeStringField("owner", step.owner);
                writer.writeStringField("startedAt", text(step.startedAt));
                writer.writeStringField("finishedAt", text(step.finishedAt));
                writer.writeStringField("detail", step.detail);
                writer.writeEndObject();
            }
            writer.writeEndArray();
            writer.writeEndObject();
        } catch (IOException e) {
            throw new IllegalStateException(e);
        }
        return out.toString();
    }

    @SuppressWarnings("unchecked")
    public static FailoverState fromJson(String json) {
        Object root;
        try (JsonReader reader = JsonProviders.createReader(json)) {
            root = reader.readUntyped();
        } catch (IOException | RuntimeException e) {
            throw new IllegalStateException("전환 기록(JSON)을 읽지 못했다. 사람이 Blob을 확인해야 한다", e);
        }
        if (!(root instanceof Map)) {
            throw new IllegalStateException("전환 기록이 JSON 객체가 아니다. 사람이 Blob을 확인해야 한다");
        }
        Map<String, Object> map = (Map<String, Object>) root;

        FailoverState state = new FailoverState();
        try {
            state.status = Status.valueOf(String.valueOf(map.get("status")));
            state.createdAt = instant(map.get("createdAt"));
            state.completedAt = instant(map.get("completedAt"));
            if (map.get("trigger") instanceof Map) {
                Map<String, Object> trigger = (Map<String, Object>) map.get("trigger");
                state.alarmName = string(trigger.get("alarmName"));
                state.alarmStateChangeTime = string(trigger.get("alarmStateChangeTime"));
                state.messageId = string(trigger.get("messageId"));
            }
            if (map.get("steps") instanceof List) {
                for (Object item : (List<Object>) map.get("steps")) {
                    Map<String, Object> entry = (Map<String, Object>) item;
                    Step step = new Step();
                    step.status = StepStatus.valueOf(String.valueOf(entry.get("status")));
                    step.attempts = entry.get("attempts") instanceof Number number ? number.intValue() : 0;
                    step.owner = string(entry.get("owner"));
                    step.startedAt = instant(entry.get("startedAt"));
                    step.finishedAt = instant(entry.get("finishedAt"));
                    step.detail = string(entry.get("detail"));
                    state.steps.put(String.valueOf(entry.get("name")), step);
                }
            }
        } catch (RuntimeException e) {
            // 읽을 수 없는 기록을 "기록 없음"으로 보고 처음부터 다시 실행하면 안 된다
            throw new IllegalStateException("전환 기록의 형식이 다르다. 사람이 Blob을 확인해야 한다", e);
        }
        return state;
    }

    private static String text(Instant value) {
        return value == null ? null : value.toString();
    }

    private static String string(Object value) {
        return value == null ? null : String.valueOf(value);
    }

    private static Instant instant(Object value) {
        return value == null ? null : Instant.parse(String.valueOf(value));
    }
}
