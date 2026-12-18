package com.ticketing.sync.aws;

import com.ticketing.sync.secret.SecretSync;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import software.amazon.awssdk.services.secretsmanager.SecretsManagerClient;
import software.amazon.awssdk.services.secretsmanager.model.ResourceExistsException;
import software.amazon.awssdk.services.secretsmanager.model.ResourceNotFoundException;
import software.amazon.awssdk.services.secretsmanager.model.Tag;

public final class SecretsManagerTarget implements SecretSync.Target {

    private final SecretsManagerClient client;

    public SecretsManagerTarget(SecretsManagerClient client) {
        this.client = client;
    }

    @Override
    public Optional<SecretSync.TargetSecret> find(String name) {
        try {
            // 삭제 예약된 비밀은 InvalidRequestException으로 실패한다 (dead-letter로 드러나게 둔다)
            return Optional.of(new SecretSync.TargetSecret(
                    client.getSecretValue(request -> request.secretId(name)).secretString()));
        } catch (ResourceNotFoundException e) {
            return Optional.empty();
        }
    }

    @Override
    public void create(String name, String value, String versionId, Map<String, String> tags) {
        try {
            client.createSecret(request -> request
                    .name(name)
                    .secretString(value)
                    .clientRequestToken(versionId)
                    .tags(toTags(tags)));
        } catch (ResourceExistsException e) {
            // 동시에 온 다른 이벤트가 먼저 만들었다
            update(name, value, versionId, tags);
        }
    }

    @Override
    public void update(String name, String value, String versionId, Map<String, String> tags) {
        // 태그 먼저. 값 쓰기가 실패하면 재시도 때 둘 다 다시 한다
        client.tagResource(request -> request.secretId(name).tags(toTags(tags)));
        client.putSecretValue(request -> request
                .secretId(name)
                .secretString(value)
                .clientRequestToken(versionId));
    }

    private static List<Tag> toTags(Map<String, String> tags) {
        return tags.entrySet().stream()
                .map(entry -> Tag.builder().key(entry.getKey()).value(entry.getValue()).build())
                .toList();
    }
}
