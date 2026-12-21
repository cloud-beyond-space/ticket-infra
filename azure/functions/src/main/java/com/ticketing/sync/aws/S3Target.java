package com.ticketing.sync.aws;

import com.ticketing.sync.blob.BlobSync;
import java.io.InputStream;
import java.util.Map;
import java.util.Optional;
import java.util.function.Supplier;
import software.amazon.awssdk.core.sync.RequestBody;
import software.amazon.awssdk.services.s3.S3Client;
import software.amazon.awssdk.services.s3.model.HeadObjectResponse;
import software.amazon.awssdk.services.s3.model.S3Exception;

public final class S3Target implements BlobSync.Target {

    private static final String DEFAULT_CONTENT_TYPE = "application/octet-stream";

    private final S3Client client;
    private final String bucket;

    public S3Target(S3Client client, String bucket) {
        this.client = client;
        this.bucket = bucket;
    }

    @Override
    public Optional<BlobSync.TargetObject> head(String key) {
        try {
            HeadObjectResponse response = client.headObject(request -> request.bucket(bucket).key(key));
            return Optional.of(new BlobSync.TargetObject(response.eTag(), response.metadata(), response.lastModified()));
        } catch (S3Exception e) {
            // NoSuchKeyException 포함. 403은 권한 문제라 그대로 던진다
            if (e.statusCode() == 404) {
                return Optional.empty();
            }
            throw e;
        }
    }

    @Override
    public void put(String key, long size, String contentType, Map<String, String> metadata,
                    Supplier<InputStream> body) {
        String type = (contentType == null || contentType.isBlank()) ? DEFAULT_CONTENT_TYPE : contentType;
        // 길이를 아는 스트림을 그대로 흘려보낸다. SDK가 재시도하면 공급자에서 새 스트림을 받는다
        client.putObject(
                request -> request.bucket(bucket).key(key).contentType(type).metadata(metadata),
                RequestBody.fromContentProvider(body::get, size, type));
    }

    @Override
    public void delete(String key) {
        client.deleteObject(request -> request.bucket(bucket).key(key));
    }
}
