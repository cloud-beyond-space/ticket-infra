package com.ticketing.sync.secret;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class SecretScopeTest {

    private final SecretScope scope = new SecretScope("ticketing--");

    /** core/modules/data/locals.tf 의 password 키 + main-keyvault.tf 의 redis-password. 이름이 바뀌면 여기도 바꾼다. */
    @ParameterizedTest
    @ValueSource(strings = {"mysql-admin-password", "db-owner-password", "db-app-password", "redis-password"})
    void Terraform이_쓰는_비밀은_Azure_전용이다(String name) {
        assertTrue(SecretScope.isAzureOnly(name));
        assertFalse(scope.isSynced(name));
        // 접두사 설정이 비어 있어도 막는다
        assertFalse(new SecretScope("").isSynced(name));
        assertFalse(new SecretScope(null).isSynced(name));
    }

    @ParameterizedTest
    @ValueSource(strings = {"MySQL-Admin-Password", "REDIS-PASSWORD", "azure--mysql-failback-repl-password", "Azure--x"})
    void 대소문자가_달라도_azure_접두사도_Azure_전용이다(String name) {
        assertTrue(SecretScope.isAzureOnly(name));
        assertFalse(new SecretScope("").isSynced(name));
    }

    @Test
    void 동기화_접두사로_시작하는_비밀만_대상이다() {
        assertTrue(scope.isSynced("ticketing--prod--db-password"));
        assertTrue(scope.isSynced("ticketing--jwt"));

        assertFalse(scope.isSynced("app--jwt"));
        assertFalse(scope.isSynced("ticketing-jwt"));
        assertFalse(scope.isSynced("Ticketing--jwt"));
        assertFalse(scope.isSynced(null));
        assertFalse(SecretScope.isAzureOnly(null));
    }

    @Test
    void 접두사가_Azure_전용_이름과_겹치면_설정_오류다() {
        assertThrows(IllegalArgumentException.class, () -> new SecretScope("azure--"));
        assertThrows(IllegalArgumentException.class, () -> new SecretScope("redis-password"));
        assertEquals("ticketing--", scope.syncPrefix());
    }

    /** Terraform이 쓰는 이름과 기본 동기화 접두사가 겹치지 않는다는 것을 고정해 둔다. */
    @Test
    void Azure_전용_이름은_기본_접두사와_겹치지_않는다() {
        for (String name : SecretScope.AZURE_ONLY_NAMES) {
            assertFalse(scope.hasSyncPrefix(name), name);
        }
        assertFalse(scope.hasSyncPrefix(SecretScope.AZURE_ONLY_PREFIX + "x"));
    }
}
