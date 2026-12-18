package com.ticketing.sync;

import com.azure.json.JsonProviders;
import com.azure.json.JsonReader;
import java.io.IOException;
import java.time.Instant;
import java.time.OffsetDateTime;
import java.time.format.DateTimeParseException;
import java.util.Map;

/** Event Grid 이벤트 한 건(JSON 문자열) 파싱. Event Grid 스키마와 CloudEvents 스키마를 둘 다 받는다. */
public final class EventGridEvents {

    /**
     * data에는 이름 · URL 같은 메타데이터만 있다. 비밀 값이나 파일 본문은 없다.
     * time은 이벤트가 생긴 시각이다. 없거나 읽지 못하면 null.
     */
    public record Event(String id, String type, String subject, Instant time, Map<String, Object> data) {

        /** data 필드를 대소문자 구분 없이 읽는다 (Key Vault는 ObjectName, Storage는 url 처럼 표기가 다르다). */
        public String dataString(String field) {
            for (Map.Entry<String, Object> entry : data.entrySet()) {
                if (entry.getKey().equalsIgnoreCase(field) && entry.getValue() != null) {
                    return String.valueOf(entry.getValue());
                }
            }
            return null;
        }

        public String requiredDataString(String field) {
            String value = dataString(field);
            if (value == null || value.isBlank()) {
                throw new IllegalArgumentException("이벤트 data에 " + field + " 가 없다 (id=" + id + ")");
            }
            return value;
        }
    }

    private EventGridEvents() {
    }

    @SuppressWarnings("unchecked")
    public static Event parse(String json) {
        if (json == null || json.isBlank()) {
            throw new IllegalArgumentException("빈 이벤트");
        }
        Object root;
        try (JsonReader reader = JsonProviders.createReader(json)) {
            root = reader.readUntyped();
        } catch (IOException e) {
            throw new IllegalArgumentException("이벤트 JSON을 읽지 못했다", e);
        }
        if (!(root instanceof Map)) {
            throw new IllegalArgumentException("이벤트가 JSON 객체가 아니다");
        }
        Map<String, Object> event = (Map<String, Object>) root;

        // Event Grid 스키마는 eventType, CloudEvents 스키마는 type
        Object type = event.containsKey("eventType") ? event.get("eventType") : event.get("type");
        Object data = event.get("data");
        if (type == null || !(data instanceof Map)) {
            throw new IllegalArgumentException("이벤트에 eventType 또는 data가 없다");
        }
        // Event Grid 스키마는 eventTime, CloudEvents 스키마는 time
        Object time = event.containsKey("eventTime") ? event.get("eventTime") : event.get("time");
        return new Event(
                String.valueOf(event.get("id")),
                String.valueOf(type),
                String.valueOf(event.get("subject")),
                parseTime(time),
                (Map<String, Object>) data);
    }

    static Instant parseTime(Object value) {
        if (value == null) {
            return null;
        }
        try {
            return OffsetDateTime.parse(String.valueOf(value).trim()).toInstant();
        } catch (DateTimeParseException e) {
            return null;
        }
    }
}
