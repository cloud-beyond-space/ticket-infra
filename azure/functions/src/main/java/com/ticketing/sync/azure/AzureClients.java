package com.ticketing.sync.azure;

import com.azure.core.credential.TokenCredential;
import com.azure.core.credential.TokenRequestContext;
import com.azure.identity.ManagedIdentityCredentialBuilder;
import com.azure.security.keyvault.secrets.SecretClient;
import com.azure.security.keyvault.secrets.SecretClientBuilder;
import com.azure.storage.blob.BlobServiceClient;
import com.azure.storage.blob.BlobServiceClientBuilder;
import com.ticketing.sync.Env;

/** Azure 쪽 클라이언트. 인스턴스가 살아 있는 동안 재사용한다(콜드 스타트 한 번만 만든다). */
public final class AzureClients {

    private AzureClients() {
    }

    /** 사용자 할당 관리 ID. 앱에 ID가 여러 개 붙을 수 있어 client ID로 지정한다. */
    private static final class Credential {
        static final TokenCredential INSTANCE = new ManagedIdentityCredentialBuilder()
                .clientId(Env.required("AZURE_CLIENT_ID"))
                .build();
    }

    private static final class KeyVault {
        // Private Endpoint로 나간다 (VNet 통합 + privatelink.vaultcore.azure.net)
        static final SecretClient INSTANCE = new SecretClientBuilder()
                .vaultUrl(Env.required("KEY_VAULT_URI"))
                .credential(Credential.INSTANCE)
                .buildClient();
    }

    private static final class Blob {
        static final BlobServiceClient INSTANCE = new BlobServiceClientBuilder()
                .endpoint(Env.required("STORAGE_BLOB_ENDPOINT"))
                .credential(Credential.INSTANCE)
                .buildClient();
    }

    public static SecretClient keyVault() {
        return KeyVault.INSTANCE;
    }

    public static BlobServiceClient blob() {
        return Blob.INSTANCE;
    }

    /** 관리 ID의 액세스 토큰. 장애 전환 함수가 AKS API 서버(서버 앱 ID/.default)를 부를 때 쓴다. */
    public static String accessToken(String scope) {
        return Credential.INSTANCE.getTokenSync(new TokenRequestContext().addScopes(scope)).getToken();
    }

    /**
     * AWS에 낼 Entra 토큰. TOKEN_AUDIENCE(App ID URI)가 토큰의 aud가 된다.
     * 관리 ID 토큰 엔드포인트는 scope가 아니라 resource를 받으므로 라이브러리가 "/.default"를 떼고 넘긴다.
     */
    public static String awsFederationToken() {
        String audience = Env.required("TOKEN_AUDIENCE");
        String scope = audience.endsWith("/.default") ? audience : audience + "/.default";
        return Credential.INSTANCE.getTokenSync(new TokenRequestContext().addScopes(scope)).getToken();
    }
}
