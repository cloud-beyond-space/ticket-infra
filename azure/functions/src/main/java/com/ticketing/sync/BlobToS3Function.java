package com.ticketing.sync;

import com.azure.storage.blob.BlobUrlParts;
import com.microsoft.azure.functions.ExecutionContext;
import com.microsoft.azure.functions.annotation.EventGridTrigger;
import com.microsoft.azure.functions.annotation.FunctionName;
import com.ticketing.sync.aws.AwsClients;
import com.ticketing.sync.aws.S3Target;
import com.ticketing.sync.azure.AzureClients;
import com.ticketing.sync.azure.BlobSource;
import com.ticketing.sync.blob.BlobSync;
import java.net.URI;
import java.util.logging.Logger;

/**
 * 흐름 9: Blob -> Event Grid -> (이 함수) -> VPN -> S3 인터페이스 엔드포인트.
 * 이벤트에는 URL · ETag만 있어서 본문은 Blob(Private Endpoint)에서 스트림으로 읽어 그대로 S3에 올린다.
 * 실패하면 예외를 그대로 던진다. Event Grid가 재시도하고 끝내 실패하면 dead-letter로 보낸다.
 */
public class BlobToS3Function {

    static final String CREATED = "Microsoft.Storage.BlobCreated";
    static final String DELETED = "Microsoft.Storage.BlobDeleted";

    private static final class Holder {
        static final BlobSync SYNC = new BlobSync(
                new BlobSource(AzureClients.blob()),
                new S3Target(AwsClients.s3(), Env.required("AWS_S3_BUCKET")),
                Env.optional("BLOB_SYNC_CONTAINER", "assets"),
                Env.originTag(),
                // AWS가 주 사이트인 동안은 끈다(기본). 전환 뒤 Azure가 주가 되면 true로 바꾼다
                "true".equalsIgnoreCase(Env.optional("BLOB_SYNC_DELETE", "false")));
    }

    @FunctionName("BlobToS3")
    public void run(
            @EventGridTrigger(name = "event") String content,
            final ExecutionContext context) {
        Logger log = context.getLogger();
        EventGridEvents.Event event = EventGridEvents.parse(content);

        boolean created = CREATED.equalsIgnoreCase(event.type());
        boolean deleted = DELETED.equalsIgnoreCase(event.type());
        if (!created && !deleted) {
            log.info(() -> "건너뜀(대상 이벤트 아님): " + event.type() + " id=" + event.id());
            return;
        }

        BlobUrlParts parts = BlobUrlParts.parse(event.requiredDataString("url"));
        requireConfiguredAccount(parts.getHost());
        String container = parts.getBlobContainerName();
        String blobName = parts.getBlobName();
        if (container == null || blobName == null || blobName.isEmpty()) {
            throw new IllegalArgumentException("이벤트 URL에서 컨테이너 · Blob 이름을 읽지 못했다 (id=" + event.id() + ")");
        }

        BlobSync.Result result = created
                ? Holder.SYNC.onCreated(container, blobName, log)
                : Holder.SYNC.onDeleted(container, blobName, event.time(), log);
        log.info(() -> "BlobToS3 " + result + " blob=" + container + "/" + blobName + " eventId=" + event.id());
    }

    /** 이벤트의 URL을 그대로 믿고 다른 계정에 토큰을 내지 않는다. */
    private static void requireConfiguredAccount(String host) {
        String configured = URI.create(Env.required("STORAGE_BLOB_ENDPOINT")).getHost();
        if (configured == null || !configured.equalsIgnoreCase(host)) {
            throw new IllegalStateException("STORAGE_BLOB_ENDPOINT와 다른 Storage 계정의 이벤트다: " + host);
        }
    }
}
