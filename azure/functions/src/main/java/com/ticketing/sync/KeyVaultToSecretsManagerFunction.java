package com.ticketing.sync;

import com.microsoft.azure.functions.ExecutionContext;
import com.microsoft.azure.functions.annotation.EventGridTrigger;
import com.microsoft.azure.functions.annotation.FunctionName;
import com.ticketing.sync.aws.AwsClients;
import com.ticketing.sync.aws.SecretsManagerTarget;
import com.ticketing.sync.azure.AzureClients;
import com.ticketing.sync.azure.KeyVaultSecretSource;
import com.ticketing.sync.secret.SecretNameMapper;
import com.ticketing.sync.secret.SecretScope;
import com.ticketing.sync.secret.SecretSync;
import java.net.URI;
import java.util.logging.Logger;

/**
 * 흐름 7: Key Vault -> Event Grid -> (이 함수) -> VPN -> Secrets Manager 인터페이스 엔드포인트.
 * 이벤트에는 비밀 이름 · 버전만 있고 값은 없어서 Key Vault(Private Endpoint)에서 다시 읽는다.
 * 실패하면 예외를 그대로 던진다. Event Grid가 재시도하고 끝내 실패하면 dead-letter로 보낸다.
 */
public class KeyVaultToSecretsManagerFunction {

    static final String EVENT_TYPE = "Microsoft.KeyVault.SecretNewVersionCreated";

    private static final class Holder {
        static final SecretSync SYNC = new SecretSync(
                new KeyVaultSecretSource(AzureClients.keyVault()),
                new SecretsManagerTarget(AwsClients.secretsManager()),
                new SecretNameMapper(Env.optional("AWS_SECRET_PREFIX", ""), new SecretScope(Env.optional("KEYVAULT_SYNC_PREFIX", ""))),
                Env.originTag(),
                Env.optional("KEYVAULT_SYNC_PREFIX", ""));
    }

    @FunctionName("KeyVaultToSecretsManager")
    public void run(
            @EventGridTrigger(name = "event") String content,
            final ExecutionContext context) {
        Logger log = context.getLogger();
        EventGridEvents.Event event = EventGridEvents.parse(content);

        if (!EVENT_TYPE.equalsIgnoreCase(event.type())) {
            log.info(() -> "건너뜀(대상 이벤트 아님): " + event.type() + " id=" + event.id());
            return;
        }

        String vaultName = event.requiredDataString("VaultName");
        String secretName = event.requiredDataString("ObjectName");
        requireConfiguredVault(vaultName);

        SecretSync.Result result = Holder.SYNC.sync(secretName, log);
        log.info(() -> "KeyVaultToSecretsManager " + result + " secret=" + secretName + " eventId=" + event.id());
    }

    /** 다른 Key Vault의 이벤트가 잘못 연결돼 있으면 조용히 엉뚱한 값을 보내지 않고 실패시킨다. */
    private static void requireConfiguredVault(String vaultName) {
        String host = URI.create(Env.required("KEY_VAULT_URI")).getHost();
        if (host == null || !host.toLowerCase().startsWith(vaultName.toLowerCase() + ".")) {
            throw new IllegalStateException("KEY_VAULT_URI와 다른 Key Vault의 이벤트다: " + vaultName);
        }
    }
}
