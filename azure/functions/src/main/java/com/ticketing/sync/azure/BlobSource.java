package com.ticketing.sync.azure;

import com.azure.storage.blob.BlobClient;
import com.azure.storage.blob.BlobServiceClient;
import com.azure.storage.blob.models.BlobProperties;
import com.azure.storage.blob.models.BlobRequestConditions;
import com.azure.storage.blob.models.BlobStorageException;
import com.azure.storage.blob.options.BlobInputStreamOptions;
import com.ticketing.sync.blob.BlobSync;
import java.io.InputStream;
import java.util.Map;
import java.util.Optional;

public final class BlobSource implements BlobSync.Source {

    private final BlobServiceClient client;

    public BlobSource(BlobServiceClient client) {
        this.client = client;
    }

    @Override
    public Optional<BlobSync.SourceBlob> head(String container, String blobName) {
        BlobProperties properties;
        try {
            properties = blob(container, blobName).getProperties();
        } catch (BlobStorageException e) {
            if (e.getStatusCode() == 404) {
                return Optional.empty();
            }
            throw e;
        }
        Map<String, String> metadata = properties.getMetadata() == null ? Map.of() : properties.getMetadata();
        return Optional.of(new BlobSync.SourceBlob(
                properties.getBlobSize(),
                properties.getETag(),
                properties.getContentType(),
                properties.getContentMd5(),
                metadata));
    }

    @Override
    public InputStream open(String container, String blobName, String etag) {
        // 조각(기본 4 MiB)씩 내려받는 스트림. 읽는 도중 Blob이 바뀌면 412로 실패해 반쪽짜리 복사를 막는다
        return blob(container, blobName).openInputStream(new BlobInputStreamOptions()
                .setRequestConditions(new BlobRequestConditions().setIfMatch(etag)));
    }

    private BlobClient blob(String container, String blobName) {
        return client.getBlobContainerClient(container).getBlobClient(blobName);
    }
}
