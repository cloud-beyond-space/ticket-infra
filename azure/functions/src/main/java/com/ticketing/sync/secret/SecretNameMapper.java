package com.ticketing.sync.secret;

import java.util.regex.Pattern;

/**
 * Key Vault 비밀 이름 <-> Secrets Manager 비밀 이름.
 *
 * Key Vault 이름은 영숫자와 '-'만 된다(1~127자). Secrets Manager 이름은 '/'로 계층을 나누는 게 보통이다.
 * 규칙: Secrets Manager의 '/' 를 Key Vault에서는 '--' 로 쓴다. (선택) AWS 쪽에만 붙는 접두사를 둔다.
 *
 *   Key Vault  ticketing--prod--db-password   <->   Secrets Manager  [접두사]ticketing/prod/db-password
 *
 * 왕복이 깨지는 이름('---', 앞뒤 '-', '_' 등)은 변환하지 않고 예외를 던진다.
 * Azure 전용 이름(SecretScope)은 어느 방향으로도 변환하지 않는다: Key Vault -> AWS 는 물론,
 * AWS 이름이 Azure 전용 이름이나 동기화 접두사 밖의 이름으로 바뀌는 경우도 거부한다.
 * 반대 방향(AWS Lambda)도 같은 규칙을 써야 한다.
 */
public final class SecretNameMapper {

    private static final String KV_SEPARATOR = "--";
    private static final String SM_SEPARATOR = "/";

    private static final Pattern KV_NAME = Pattern.compile("[0-9A-Za-z-]{1,127}");
    // 계층 한 칸: 영숫자로 시작 · 끝나고, 안에서 '-'가 연달아 나오지 않는다
    private static final Pattern SEGMENT = Pattern.compile("[0-9A-Za-z]+(-[0-9A-Za-z]+)*");
    // Secrets Manager가 허용하는 문자: 영숫자와 /_+=.@-
    private static final Pattern SM_PREFIX = Pattern.compile("[0-9A-Za-z/_+=.@-]*");
    private static final int SM_MAX_LENGTH = 512;

    private final String awsPrefix;
    private final SecretScope scope;

    /** 동기화 접두사 없이 쓴다(Azure 전용 이름만 막는다). */
    public SecretNameMapper(String awsPrefix) {
        this(awsPrefix, new SecretScope(""));
    }

    /**
     * @param awsPrefix Secrets Manager 쪽에만 붙는 접두사. 없으면 빈 문자열
     * @param scope     동기화 대상 규칙. 대상이 아닌 이름은 변환하지 않는다
     */
    public SecretNameMapper(String awsPrefix, SecretScope scope) {
        this.awsPrefix = awsPrefix == null ? "" : awsPrefix;
        this.scope = scope;
        if (!SM_PREFIX.matcher(this.awsPrefix).matches()) {
            throw new IllegalArgumentException("Secrets Manager 접두사에 쓸 수 없는 문자가 있다");
        }
    }

    public String toSecretsManagerName(String keyVaultName) {
        if (keyVaultName == null || !KV_NAME.matcher(keyVaultName).matches()) {
            throw new IllegalArgumentException("Key Vault 비밀 이름이 아니다: " + keyVaultName);
        }
        requireSynced(keyVaultName);
        String[] segments = keyVaultName.split(KV_SEPARATOR, -1);
        for (String segment : segments) {
            if (!SEGMENT.matcher(segment).matches()) {
                throw new IllegalArgumentException(
                        "왕복 변환이 안 되는 Key Vault 비밀 이름이다('---', 앞뒤 '-' 불가): " + keyVaultName);
            }
        }
        String name = awsPrefix + String.join(SM_SEPARATOR, segments);
        if (name.length() > SM_MAX_LENGTH) {
            throw new IllegalArgumentException("Secrets Manager 이름이 512자를 넘는다: " + keyVaultName);
        }
        return name;
    }

    public String toKeyVaultName(String secretsManagerName) {
        if (secretsManagerName == null || !secretsManagerName.startsWith(awsPrefix)) {
            throw new IllegalArgumentException("접두사가 맞지 않는 Secrets Manager 이름이다: " + secretsManagerName);
        }
        String[] segments = secretsManagerName.substring(awsPrefix.length()).split(SM_SEPARATOR, -1);
        for (String segment : segments) {
            if (!SEGMENT.matcher(segment).matches()) {
                throw new IllegalArgumentException(
                        "Key Vault 이름으로 바꿀 수 없는 Secrets Manager 이름이다('_+=.@', '--', 앞뒤 '-' 불가): "
                                + secretsManagerName);
            }
        }
        String name = String.join(KV_SEPARATOR, segments);
        if (name.length() > 127) {
            throw new IllegalArgumentException("Key Vault 이름이 127자를 넘는다: " + secretsManagerName);
        }
        // AWS 비밀 db-app-password 가 Key Vault 의 db-app-password(Azure MySQL 비밀번호)를 덮어쓰는 일을 막는다
        requireSynced(name);
        return name;
    }

    private void requireSynced(String keyVaultName) {
        if (SecretScope.isAzureOnly(keyVaultName)) {
            throw new IllegalArgumentException("Azure 전용 비밀이다. 동기화하지 않는다: " + keyVaultName);
        }
        if (!scope.hasSyncPrefix(keyVaultName)) {
            throw new IllegalArgumentException(
                    "동기화 접두사(" + scope.syncPrefix() + ")로 시작하지 않는 비밀이다. 동기화하지 않는다: " + keyVaultName);
        }
    }
}
