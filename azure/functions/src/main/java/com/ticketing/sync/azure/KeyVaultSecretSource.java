package com.ticketing.sync.azure;

import com.azure.core.exception.ResourceNotFoundException;
import com.azure.security.keyvault.secrets.SecretClient;
import com.azure.security.keyvault.secrets.models.KeyVaultSecret;
import com.azure.security.keyvault.secrets.models.SecretProperties;
import com.ticketing.sync.secret.SecretSync;
import java.util.Map;
import java.util.Optional;

public final class KeyVaultSecretSource implements SecretSync.Source {

    private final SecretClient client;

    public KeyVaultSecretSource(SecretClient client) {
        this.client = client;
    }

    @Override
    public Optional<SecretSync.SourceSecret> latest(String keyVaultName) {
        KeyVaultSecret secret;
        try {
            secret = client.getSecret(keyVaultName);
        } catch (ResourceNotFoundException e) {
            // 이벤트 뒤에 삭제됐다. 비활성(disabled) 비밀은 403이라 여기로 오지 않고 실패한다
            return Optional.empty();
        }
        SecretProperties properties = secret.getProperties();
        Map<String, String> tags = properties.getTags() == null ? Map.of() : properties.getTags();
        boolean managed = Boolean.TRUE.equals(properties.isManaged());
        return Optional.of(new SecretSync.SourceSecret(properties.getVersion(), secret.getValue(), tags, managed));
    }
}
