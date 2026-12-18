package com.ticketing.sync;

/** 앱 설정(환경 변수) 읽기. 값이 없으면 바로 실패시켜 Event Grid가 재시도 · dead-letter 하게 한다. */
public final class Env {

    public static final String ORIGIN_AZURE = "azure";
    public static final String ORIGIN_AWS = "aws";

    private Env() {
    }

    public static String required(String name) {
        String value = System.getenv(name);
        if (value == null || value.isBlank()) {
            throw new IllegalStateException("앱 설정이 없다: " + name);
        }
        return value.trim();
    }

    public static String optional(String name, String defaultValue) {
        String value = System.getenv(name);
        return (value == null || value.isBlank()) ? defaultValue : value.trim();
    }

    /** 출처 표시에 쓰는 키 이름. Key Vault 태그 · AWS 태그 · Blob 메타데이터 · S3 메타데이터에 같은 이름을 쓴다. */
    public static String originTag() {
        String tag = optional("SYNC_ORIGIN_TAG", "origin");
        // Blob 메타데이터 키는 C# 식별자 규칙을 따른다. 하이픈을 쓰면 Blob 쪽에서 깨진다
        if (!tag.matches("[A-Za-z][A-Za-z0-9]*")) {
            throw new IllegalStateException("SYNC_ORIGIN_TAG는 영문자로 시작하는 영숫자여야 한다");
        }
        return tag;
    }
}
