package com.ticketing.sync.azure;

import com.azure.core.http.rest.Response;
import com.azure.core.util.BinaryData;
import com.azure.core.util.Context;
import com.azure.storage.blob.BlobClient;
import com.azure.storage.blob.BlobContainerClient;
import com.azure.storage.blob.BlobServiceClient;
import com.azure.storage.blob.models.BlobDownloadContentResponse;
import com.azure.storage.blob.models.BlobRequestConditions;
import com.azure.storage.blob.models.BlobStorageException;
import com.azure.storage.blob.models.BlockBlobItem;
import com.azure.storage.blob.options.BlobParallelUploadOptions;
import com.ticketing.sync.failover.FailoverRunner;
import java.util.Optional;

/**
 * 장애 전환 기록(마커)을 Blob 하나에 둔다. 조건부 쓰기(If-None-Match: * · If-Match: etag)가 잠금 역할을 한다.
 * 함수 관리 ID(Storage Blob Data Owner)로 접근한다. 동기화 컨테이너(assets)와 다른 컨테이너라 BlobToS3 대상이 아니다.
 */
public final class FailoverStateBlob implements FailoverRunner.StateStore {

    private final BlobContainerClient container;
    private final BlobClient blob;

    public FailoverStateBlob(BlobServiceClient client, String containerName, String blobName) {
        this.container = client.getBlobContainerClient(containerName);
        this.blob = container.getBlobClient(blobName);
    }

    @Override
    public Optional<FailoverRunner.Snapshot> load() {
        try {
            BlobDownloadContentResponse response = blob.downloadContentWithResponse(null, null, null, Context.NONE);
            return Optional.of(new FailoverRunner.Snapshot(
                    response.getValue().toString(),
                    response.getDeserializedHeaders().getETag()));
        } catch (BlobStorageException e) {
            // 컨테이너가 없어도 404다
            if (e.getStatusCode() == 404) {
                return Optional.empty();
            }
            throw e;
        }
    }

    @Override
    public Optional<String> createIfAbsent(String json) {
        // Terraform이 컨테이너를 만들어 두지만, 없으면 만든다(Storage Blob Data Owner에 컨테이너 생성 권한이 있다)
        container.createIfNotExists();
        return upload(json, new BlobRequestConditions().setIfNoneMatch("*"));
    }

    @Override
    public Optional<String> replaceIfMatch(String json, String etag) {
        return upload(json, new BlobRequestConditions().setIfMatch(etag));
    }

    private Optional<String> upload(String json, BlobRequestConditions conditions) {
        try {
            Response<BlockBlobItem> response = blob.uploadWithResponse(
                    new BlobParallelUploadOptions(BinaryData.fromString(json)).setRequestConditions(conditions),
                    null, Context.NONE);
            return Optional.of(response.getValue().getETag());
        } catch (BlobStorageException e) {
            // 409 BlobAlreadyExists(If-None-Match: *) · 412 ConditionNotMet(If-Match): 다른 호출이 먼저 썼다
            if (e.getStatusCode() == 409 || e.getStatusCode() == 412) {
                return Optional.empty();
            }
            throw e;
        }
    }
}
