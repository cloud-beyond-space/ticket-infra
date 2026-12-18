package com.ticketing.sync.secret;

import com.ticketing.sync.Env;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.logging.Logger;

/**
 * Key Vault -> Secrets Manager 동기화 판단. SDK와 떨어뜨려 두어 단위 테스트로 검증한다.
 *
 * 되돌이(loop) 방지
 *  1) Key Vault 최신 버전의 출처 태그가 aws면 건너뛴다 (AWS Lambda가 쓴 버전).
 *  2) AWS의 현재 값과 해시가 같으면 건너뛴다 (태그가 빠져도 여기서 멈춘다).
 *  3) AWS에 쓸 때 출처 태그(azure)와 버전 ID를 남긴다 (반대 방향 Lambda가 건너뛸 근거).
 *
 * 동기화 범위(SecretScope)
 *  - Azure 전용 비밀(mysql-admin-password · db-*-password · redis-password · azure--*)은 접두사 설정과 무관하게 보내지 않는다.
 *  - 그 밖에는 동기화 접두사로 시작하는 비밀만 보낸다. 값을 읽기 전에 거른다.
 */
public final class SecretSync {

    public enum Result {
        CREATED, UPDATED, SKIPPED_AZURE_ONLY, SKIPPED_FILTERED, SKIPPED_NOT_FOUND, SKIPPED_MANAGED, SKIPPED_ORIGIN_AWS, SKIPPED_SAME_VALUE
    }

    /** Key Vault 비밀의 최신 버전. toString에 값을 넣지 않는다. */
    public record SourceSecret(String version, String value, Map<String, String> tags, boolean managed) {
        @Override
        public String toString() {
            return "SourceSecret[version=" + version + ", managed=" + managed + "]";
        }
    }

    /** Secrets Manager에 이미 있는 비밀. 바이너리 비밀이면 value가 null이다. */
    public record TargetSecret(String value) {
        @Override
        public String toString() {
            return "TargetSecret[]";
        }
    }

    public interface Source {
        /** 최신 버전을 읽는다. 없으면(삭제됨) empty. */
        Optional<SourceSecret> latest(String keyVaultName);
    }

    public interface Target {
        Optional<TargetSecret> find(String name);

        void create(String name, String value, String versionId, Map<String, String> tags);

        /** 태그를 먼저 붙이고 값을 쓴다. */
        void update(String name, String value, String versionId, Map<String, String> tags);
    }

    private final Source source;
    private final Target target;
    private final SecretNameMapper mapper;
    private final String originTag;
    private final SecretScope scope;

    public SecretSync(Source source, Target target, SecretNameMapper mapper, String originTag, String keyVaultPrefix) {
        this.source = source;
        this.target = target;
        this.mapper = mapper;
        this.originTag = originTag;
        this.scope = new SecretScope(keyVaultPrefix);
    }

    public Result sync(String keyVaultName, Logger log) {
        // Key Vault 값을 읽기 전에 거른다. Azure 전용 비밀은 읽지도 않는다
        if (SecretScope.isAzureOnly(keyVaultName)) {
            log.info(() -> "건너뜀(Azure 전용 비밀): " + keyVaultName);
            return Result.SKIPPED_AZURE_ONLY;
        }
        if (!scope.hasSyncPrefix(keyVaultName)) {
            log.info(() -> "건너뜀(접두사 대상 아님): " + keyVaultName);
            return Result.SKIPPED_FILTERED;
        }

        // 이벤트의 버전이 아니라 최신 버전을 읽는다. 이벤트 순서가 뒤바뀌어도 옛 값으로 덮어쓰지 않는다
        Optional<SourceSecret> found = source.latest(keyVaultName);
        if (found.isEmpty()) {
            log.info(() -> "건너뜀(Key Vault에 없음): " + keyVaultName);
            return Result.SKIPPED_NOT_FOUND;
        }
        SourceSecret secret = found.get();

        // 인증서가 관리하는 비밀(PFX)은 보내지 않는다
        if (secret.managed()) {
            log.info(() -> "건너뜀(인증서 비밀): " + keyVaultName);
            return Result.SKIPPED_MANAGED;
        }
        if (Env.ORIGIN_AWS.equalsIgnoreCase(tagValue(secret.tags(), originTag))) {
            log.info(() -> "건너뜀(출처 aws): " + keyVaultName + " version=" + secret.version());
            return Result.SKIPPED_ORIGIN_AWS;
        }

        String name = mapper.toSecretsManagerName(keyVaultName);
        Optional<TargetSecret> current = target.find(name);
        if (current.isPresent() && current.get().value() != null
                && sameValue(secret.value(), current.get().value())) {
            log.info(() -> "건너뜀(값 같음): " + keyVaultName + " -> " + name);
            return Result.SKIPPED_SAME_VALUE;
        }

        String versionId = versionId(secret.version());
        Map<String, String> tags = new LinkedHashMap<>();
        tags.put(originTag, Env.ORIGIN_AZURE);
        // AWS 태그는 비밀 단위라 한 번 붙으면 남는다. Lambda는 "이벤트의 버전 ID == 이 태그"일 때만 건너뛰어야 한다
        tags.put(originTag + "-version", versionId);

        if (current.isEmpty()) {
            target.create(name, secret.value(), versionId, tags);
            log.info(() -> "생성: " + keyVaultName + " -> " + name + " version=" + versionId);
            return Result.CREATED;
        }
        target.update(name, secret.value(), versionId, tags);
        log.info(() -> "갱신: " + keyVaultName + " -> " + name + " version=" + versionId);
        return Result.UPDATED;
    }

    /**
     * Secrets Manager 버전 ID(ClientRequestToken, 32~64자)로 Key Vault 버전(32자 hex)을 그대로 쓴다.
     * 같은 이벤트가 다시 와도 같은 ID · 같은 값이므로 AWS가 중복 쓰기를 무시한다.
     */
    static String versionId(String keyVaultVersion) {
        if (keyVaultVersion != null && keyVaultVersion.matches("[0-9A-Za-z-]{32,64}")) {
            return keyVaultVersion;
        }
        return UUID.randomUUID().toString();
    }

    static String tagValue(Map<String, String> tags, String key) {
        if (tags == null) {
            return null;
        }
        for (Map.Entry<String, String> entry : tags.entrySet()) {
            if (entry.getKey().equalsIgnoreCase(key)) {
                return entry.getValue();
            }
        }
        return null;
    }

    /** SHA-256 해시끼리 비교한다. 값 자체는 로그 · 예외 어디에도 넣지 않는다. */
    static boolean sameValue(String a, String b) {
        return MessageDigest.isEqual(sha256(a), sha256(b));
    }

    static byte[] sha256(String value) {
        try {
            return MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}
