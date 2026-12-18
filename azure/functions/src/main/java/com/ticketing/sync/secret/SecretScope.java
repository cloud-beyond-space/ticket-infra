package com.ticketing.sync.secret;

import java.util.Locale;
import java.util.Set;

/**
 * 어느 Key Vault 비밀이 AWS와 오가는지 정한다. 규칙은 하나다.
 *
 *   동기화 대상  : 이름이 동기화 접두사(KEYVAULT_SYNC_PREFIX, 기본 ticketing--)로 시작하는 비밀
 *   Azure 전용   : 그 밖의 모든 비밀. AWS로 보내지 않고, AWS에서 온 값으로 덮어쓰지도 않는다
 *
 * Azure 전용 비밀은 Terraform(core/modules/data/main-keyvault.tf)이 값을 정한다. Azure MySQL · Redis의 실제 비밀번호라
 * AWS 값으로 덮어쓰면 앱이 접속하지 못하고, 다음 apply가 다시 되돌려 값이 계속 뒤집힌다.
 * 접두사 설정이 비거나 잘못돼도 넘어가지 않게, 아래 이름은 설정과 무관하게 막는다(두 번째 방어선).
 * 반대 방향(AWS Lambda)은 이 코드가 막을 수 없다. 같은 규칙을 Lambda가 지켜야 한다(functions/README.md).
 */
public final class SecretScope {

    /** Terraform이 쓰는 이름(locals.tf 의 password + redis-password). SecretProviderClass 의 objectName 이기도 하다. */
    static final Set<String> AZURE_ONLY_NAMES = Set.of(
            "mysql-admin-password",
            "db-owner-password",
            "db-app-password",
            "redis-password");

    /** 앞으로 만드는 Azure 전용 비밀은 이 접두사로 시작하게 한다(예: azure--mysql-failback-repl-password). */
    static final String AZURE_ONLY_PREFIX = "azure--";

    private final String syncPrefix;

    /** @param syncPrefix 동기화 접두사. 빈 값이면 Azure 전용 이름을 뺀 전부가 대상이다(Terraform 변수 검증은 빈 값을 막는다) */
    public SecretScope(String syncPrefix) {
        this.syncPrefix = syncPrefix == null ? "" : syncPrefix;
        // 이런 접두사로는 아무것도 동기화되지 않는다. 설정 실수이므로 바로 알린다
        if (isAzureOnly(this.syncPrefix)) {
            throw new IllegalArgumentException("동기화 접두사가 Azure 전용 이름과 겹친다: " + this.syncPrefix);
        }
    }

    /** 설정과 무관하게 절대 동기화하지 않는 이름인가. Key Vault 이름은 대소문자를 구분하지 않는다. */
    public static boolean isAzureOnly(String keyVaultName) {
        if (keyVaultName == null) {
            return false;
        }
        String name = keyVaultName.toLowerCase(Locale.ROOT);
        return AZURE_ONLY_NAMES.contains(name) || name.startsWith(AZURE_ONLY_PREFIX);
    }

    /** 동기화 접두사로 시작하는가(Azure 전용 여부는 따로 본다). */
    public boolean hasSyncPrefix(String keyVaultName) {
        return keyVaultName != null && keyVaultName.startsWith(syncPrefix);
    }

    /** AWS와 오가도 되는 이름인가. */
    public boolean isSynced(String keyVaultName) {
        return hasSyncPrefix(keyVaultName) && !isAzureOnly(keyVaultName);
    }

    public String syncPrefix() {
        return syncPrefix;
    }
}
