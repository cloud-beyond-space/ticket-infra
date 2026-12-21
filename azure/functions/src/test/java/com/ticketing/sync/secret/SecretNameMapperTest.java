package com.ticketing.sync.secret;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;

class SecretNameMapperTest {

    private final SecretNameMapper mapper = new SecretNameMapper("");

    @ParameterizedTest
    @CsvSource({
            "db-password,                    db-password",
            "ticketing--prod--db-password,   ticketing/prod/db-password",
            "a--b,                           a/b",
            "JwtSecret1,                     JwtSecret1",
    })
    void 양방향으로_같은_이름이_나온다(String keyVaultName, String secretsManagerName) {
        assertEquals(secretsManagerName, mapper.toSecretsManagerName(keyVaultName));
        assertEquals(keyVaultName, mapper.toKeyVaultName(secretsManagerName));
    }

    @Test
    void 접두사는_AWS_쪽에만_붙는다() {
        SecretNameMapper prefixed = new SecretNameMapper("ticketing/dr/");
        assertEquals("ticketing/dr/app/jwt", prefixed.toSecretsManagerName("app--jwt"));
        assertEquals("app--jwt", prefixed.toKeyVaultName("ticketing/dr/app/jwt"));
        assertThrows(IllegalArgumentException.class, () -> prefixed.toKeyVaultName("other/app/jwt"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"", "a---b", "-a", "a-", "a----b", "--a", "a--", "a_b", "a/b", "a b"})
    void 왕복이_깨지는_Key_Vault_이름은_거부한다(String keyVaultName) {
        assertThrows(IllegalArgumentException.class, () -> mapper.toSecretsManagerName(keyVaultName));
    }

    @ParameterizedTest
    @ValueSource(strings = {"", "a_b", "a.b", "a@b", "a+b", "a=b", "a--b", "/a", "a/", "a//b", "a/-b", "a-/b"})
    void Key_Vault_이름으로_못_바꾸는_Secrets_Manager_이름은_거부한다(String secretsManagerName) {
        assertThrows(IllegalArgumentException.class, () -> mapper.toKeyVaultName(secretsManagerName));
    }

    @Test
    void 길이_제한을_넘으면_거부한다() {
        assertThrows(IllegalArgumentException.class, () -> mapper.toSecretsManagerName("a".repeat(128)));
        // '/' 하나가 '--' 두 글자가 되므로 Key Vault 쪽이 먼저 넘친다
        assertThrows(IllegalArgumentException.class, () -> mapper.toKeyVaultName("a/".repeat(60) + "a".repeat(10)));
    }

    @Test
    void 접두사에_허용되지_않는_문자가_있으면_거부한다() {
        assertThrows(IllegalArgumentException.class, () -> new SecretNameMapper("bad prefix/"));
    }

    @Test
    void null_접두사는_빈_문자열로_본다() {
        assertEquals("a/b", new SecretNameMapper(null).toSecretsManagerName("a--b"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"mysql-admin-password", "db-owner-password", "db-app-password", "redis-password",
            "azure--mysql-failback-repl-password"})
    void Azure_전용_이름은_어느_방향으로도_변환하지_않는다(String name) {
        // Key Vault -> AWS
        assertThrows(IllegalArgumentException.class, () -> mapper.toSecretsManagerName(name));
        // AWS -> Key Vault: AWS에 같은 이름의 비밀이 있어도 Azure 비밀을 덮어쓸 이름으로 바꾸지 않는다
        assertThrows(IllegalArgumentException.class, () -> mapper.toKeyVaultName(name.replace("--", "/")));
        SecretNameMapper prefixed = new SecretNameMapper("ticketing/dr/");
        assertThrows(IllegalArgumentException.class,
                () -> prefixed.toKeyVaultName("ticketing/dr/" + name.replace("--", "/")));
    }

    @Test
    void 동기화_접두사_밖의_이름은_어느_방향으로도_변환하지_않는다() {
        SecretNameMapper scoped = new SecretNameMapper("", new SecretScope("ticketing--"));

        assertEquals("ticketing/prod/db-password", scoped.toSecretsManagerName("ticketing--prod--db-password"));
        assertEquals("ticketing--prod--db-password", scoped.toKeyVaultName("ticketing/prod/db-password"));

        assertThrows(IllegalArgumentException.class, () -> scoped.toSecretsManagerName("app--jwt"));
        assertThrows(IllegalArgumentException.class, () -> scoped.toKeyVaultName("app/jwt"));
        // 접두사와 한 글자 다른 이름(ticketing-…)도 대상이 아니다
        assertThrows(IllegalArgumentException.class, () -> scoped.toKeyVaultName("ticketing-db-password"));
    }
}