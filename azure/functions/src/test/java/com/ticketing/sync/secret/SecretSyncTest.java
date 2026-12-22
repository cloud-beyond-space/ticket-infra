package com.ticketing.sync.secret;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.logging.Handler;
import java.util.logging.LogRecord;
import java.util.logging.Logger;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class SecretSyncTest {

    private static final String VERSION = "0123456789abcdef0123456789abcdef";
    private static final String VALUE = "s3cr3t-value-do-not-log";

    private final Map<String, SecretSync.SourceSecret> keyVault = new HashMap<>();
    private final FakeTarget aws = new FakeTarget();
    private final List<String> logs = new ArrayList<>();
    private Logger log;

    private SecretSync sync(String keyVaultPrefix) {
        return new SecretSync(name -> Optional.ofNullable(keyVault.get(name)), aws,
                new SecretNameMapper("ticketing/"), "origin", keyVaultPrefix);
    }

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

    @Test
    void AWS에_없으면_만들고_출처_태그를_남긴다() {
        keyVault.put("app--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));

        assertEquals(SecretSync.Result.CREATED, sync("").sync("app--jwt", log));

        assertEquals(VALUE, aws.values.get("ticketing/app/jwt"));
        assertEquals("azure", aws.tags.get("ticketing/app/jwt").get("origin"));
        assertEquals(VERSION, aws.tags.get("ticketing/app/jwt").get("origin-version"));
        assertEquals(List.of("create:" + VERSION), aws.calls);
    }

    @Test
    void 값이_다르면_갱신한다() {
        keyVault.put("app--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of("owner", "team"), false));
        aws.values.put("ticketing/app/jwt", "old");

        assertEquals(SecretSync.Result.UPDATED, sync("").sync("app--jwt", log));
        assertEquals(VALUE, aws.values.get("ticketing/app/jwt"));
        assertEquals(List.of("update:" + VERSION), aws.calls);
    }

    @Test
    void 출처가_aws인_버전은_보내지_않는다() {
        keyVault.put("app--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of("Origin", "AWS"), false));
        aws.values.put("ticketing/app/jwt", "old");

        assertEquals(SecretSync.Result.SKIPPED_ORIGIN_AWS, sync("").sync("app--jwt", log));
        assertTrue(aws.calls.isEmpty());
    }

    @Test
    void 값이_같으면_태그가_없어도_보내지_않는다() {
        keyVault.put("app--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));
        aws.values.put("ticketing/app/jwt", VALUE);

        assertEquals(SecretSync.Result.SKIPPED_SAME_VALUE, sync("").sync("app--jwt", log));
        assertTrue(aws.calls.isEmpty());
    }

    @Test
    void 같은_이벤트가_두_번_와도_한_번만_쓴다() {
        keyVault.put("app--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));

        assertEquals(SecretSync.Result.CREATED, sync("").sync("app--jwt", log));
        assertEquals(SecretSync.Result.SKIPPED_SAME_VALUE, sync("").sync("app--jwt", log));
        assertEquals(1, aws.calls.size());
    }

    @Test
    void 삭제됐거나_인증서_비밀이거나_접두사가_다르면_건너뛴다() {
        assertEquals(SecretSync.Result.SKIPPED_NOT_FOUND, sync("").sync("gone", log));

        keyVault.put("tls-cert", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), true));
        assertEquals(SecretSync.Result.SKIPPED_MANAGED, sync("").sync("tls-cert", log));

        keyVault.put("other", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));
        assertEquals(SecretSync.Result.SKIPPED_FILTERED, sync("sync--").sync("other", log));

        assertTrue(aws.calls.isEmpty());
    }

    @Test
    void AWS_쪽이_바이너리_비밀이면_문자열로_갱신한다() {
        keyVault.put("app--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));
        aws.values.put("ticketing/app/jwt", null);

        assertEquals(SecretSync.Result.UPDATED, sync("").sync("app--jwt", log));
    }

    @Test
    void 로그와_toString에_비밀_값이_없다() {
        SecretSync.SourceSecret secret = new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false);
        keyVault.put("app--jwt", secret);
        sync("").sync("app--jwt", log);
        aws.values.put("ticketing/app/jwt", "old-value-xyz");
        sync("").sync("app--jwt", log);

        assertFalse(logs.isEmpty());
        assertTrue(logs.stream().noneMatch(line -> line.contains(VALUE) || line.contains("old-value-xyz")));
        assertFalse(secret.toString().contains(VALUE));
        assertFalse(new SecretSync.TargetSecret(VALUE).toString().contains(VALUE));
    }

    @Test
    void 버전_ID는_Key_Vault_버전을_쓰고_형식이_안_맞으면_새로_만든다() {
        assertEquals(VERSION, SecretSync.versionId(VERSION));
        String generated = SecretSync.versionId("short");
        assertNotEquals("short", generated);
        assertTrue(generated.length() >= 32 && generated.length() <= 64);
        assertTrue(SecretSync.versionId(null).length() >= 32);
    }

    @Test
    void 값_비교는_해시로_한다() {
        assertTrue(SecretSync.sameValue("a", "a"));
        assertFalse(SecretSync.sameValue("a", "a "));
        assertEquals(32, SecretSync.sha256("a").length);
    }

    @Test
    void Azure_전용_비밀은_접두사가_비어_있어도_읽지도_보내지도_않는다() {
        List<String> reads = new ArrayList<>();
        SecretSync sync = new SecretSync(name -> {
            reads.add(name);
            return Optional.of(new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));
        }, aws, new SecretNameMapper("ticketing/"), "origin", "");

        for (String name : List.of("mysql-admin-password", "db-owner-password", "db-app-password", "redis-password",
                "azure--mysql-failback-repl-password")) {
            assertEquals(SecretSync.Result.SKIPPED_AZURE_ONLY, sync.sync(name, log));
        }

        assertTrue(reads.isEmpty());
        assertTrue(aws.calls.isEmpty());
    }

    @Test
    void 접두사가_있으면_그_접두사의_비밀만_보낸다() {
        keyVault.put("ticketing--prod--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));
        keyVault.put("db-app-password", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));
        keyVault.put("app--jwt", new SecretSync.SourceSecret(VERSION, VALUE, Map.of(), false));
        SecretSync sync = new SecretSync(name -> Optional.ofNullable(keyVault.get(name)), aws,
                new SecretNameMapper("", new SecretScope("ticketing--")), "origin", "ticketing--");

        assertEquals(SecretSync.Result.CREATED, sync.sync("ticketing--prod--jwt", log));
        assertEquals(SecretSync.Result.SKIPPED_AZURE_ONLY, sync.sync("db-app-password", log));
        assertEquals(SecretSync.Result.SKIPPED_FILTERED, sync.sync("app--jwt", log));

        assertEquals(List.of("create:" + VERSION), aws.calls);
        assertEquals(VALUE, aws.values.get("ticketing/prod/jwt"));
    }
    private static final class FakeTarget implements SecretSync.Target {
        final Map<String, String> values = new HashMap<>();
        final Map<String, Map<String, String>> tags = new HashMap<>();
        final List<String> calls = new ArrayList<>();

        @Override
        public Optional<SecretSync.TargetSecret> find(String name) {
            return values.containsKey(name)
                    ? Optional.of(new SecretSync.TargetSecret(values.get(name)))
                    : Optional.empty();
        }

        @Override
        public void create(String name, String value, String versionId, Map<String, String> newTags) {
            calls.add("create:" + versionId);
            values.put(name, value);
            tags.put(name, newTags);
        }

        @Override
        public void update(String name, String value, String versionId, Map<String, String> newTags) {
            calls.add("update:" + versionId);
            values.put(name, value);
            tags.put(name, newTags);
        }
    }
}
