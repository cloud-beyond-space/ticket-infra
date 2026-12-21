package com.ticketing.sync.aws;

import com.ticketing.sync.Env;
import com.ticketing.sync.azure.AzureClients;
import java.net.URI;
import software.amazon.awssdk.auth.credentials.AnonymousCredentialsProvider;
import software.amazon.awssdk.auth.credentials.AwsCredentialsProvider;
import software.amazon.awssdk.http.SdkHttpClient;
import software.amazon.awssdk.http.urlconnection.UrlConnectionHttpClient;
import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.s3.S3Client;
import software.amazon.awssdk.services.secretsmanager.SecretsManagerClient;
import software.amazon.awssdk.services.sts.StsClient;
import software.amazon.awssdk.services.sts.auth.StsAssumeRoleWithWebIdentityCredentialsProvider;
import software.amazon.awssdk.services.sts.model.AssumeRoleWithWebIdentityRequest;

/**
 * AWS 쪽 클라이언트. 저장된 AWS 키가 없다.
 * 관리 ID로 받은 Entra 토큰을 STS AssumeRoleWithWebIdentity에 내고 임시 자격 증명을 받는다.
 */
public final class AwsClients {

    private static final String ROLE_SESSION_NAME = "azure-func-sync";

    private AwsClients() {
    }

    private static final class Http {
        static final SdkHttpClient INSTANCE = UrlConnectionHttpClient.builder().build();
    }

    private static final class Credentials {
        static final AwsCredentialsProvider INSTANCE = build();

        private static AwsCredentialsProvider build() {
            String roleArn = Env.required("AWS_ROLE_ARN");

            // 리전 STS 엔드포인트(sts.<region>.amazonaws.com)로 인터넷(NAT)을 통해 나간다.
            // AssumeRoleWithWebIdentity는 서명이 필요 없어서 익명 자격 증명으로 호출한다
            StsClient sts = StsClient.builder()
                    .region(region())
                    .credentialsProvider(AnonymousCredentialsProvider.create())
                    .httpClient(Http.INSTANCE)
                    .build();

            // 임시 자격 증명이 만료에 가까워지면 SDK가 이 공급자를 다시 불러 새 Entra 토큰으로 갱신한다
            return StsAssumeRoleWithWebIdentityCredentialsProvider.builder()
                    .stsClient(sts)
                    .refreshRequest(() -> AssumeRoleWithWebIdentityRequest.builder()
                            .roleArn(roleArn)
                            .roleSessionName(ROLE_SESSION_NAME)
                            .webIdentityToken(AzureClients.awsFederationToken())
                            .build())
                    .build();
        }
    }

    private static final class Secrets {
        // VPN 너머 인터페이스 엔드포인트. 엔드포인트 전용 DNS 이름은 공용 DNS에서 사설 IP로 풀린다
        static final SecretsManagerClient INSTANCE = SecretsManagerClient.builder()
                .region(region())
                .endpointOverride(URI.create(Env.required("AWS_SECRETS_ENDPOINT")))
                .credentialsProvider(Credentials.INSTANCE)
                .httpClient(Http.INSTANCE)
                .build();
    }

    private static final class S3 {
        // S3 인터페이스 엔드포인트는 https://bucket.<vpce-id>.s3.<region>.vpce.amazonaws.com 형식이다
        static final S3Client INSTANCE = S3Client.builder()
                .region(region())
                .endpointOverride(URI.create(Env.required("AWS_S3_ENDPOINT")))
                .credentialsProvider(Credentials.INSTANCE)
                .httpClient(Http.INSTANCE)
                .build();
    }

    private static Region region() {
        return Region.of(Env.required("AWS_REGION"));
    }

    public static SecretsManagerClient secretsManager() {
        return Secrets.INSTANCE;
    }

    public static S3Client s3() {
        return S3.INSTANCE;
    }
}
