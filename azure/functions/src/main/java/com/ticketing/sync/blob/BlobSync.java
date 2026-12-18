package com.ticketing.sync.blob;

import com.ticketing.sync.Env;
import java.io.InputStream;
import java.time.Instant;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Optional;
import java.util.function.Supplier;
import java.util.logging.Logger;

/**
 * Blob -> S3 동기화 판단. SDK와 떨어뜨려 두어 단위 테스트로 검증한다.
 *
 * 되돌이(loop) 방지
 *  1) Blob 메타데이터의 출처가 aws면 건너뛴다 (AWS Lambda가 쓴 Blob).
 *  2) S3 객체가 이미 같은 Blob(ETag)에서 왔거나 MD5가 같으면 건너뛴다.
 *  3) S3에 쓸 때 메타데이터에 출처(azure)와 원본 ETag를 남긴다.
 *  4) 삭제는 S3에 객체가 있을 때만 한다 (Lambda가 지운 Blob의 삭제 이벤트는 여기서 멈춘다).
 *
 * 삭제 전파는 기본으로 꺼 둔다(BLOB_SYNC_DELETE). AWS가 주 사이트인 동안 S3는 원본이고, 삭제 이벤트는 최대 24시간 재전달된다.
 * 켰을 때도 S3 객체가 삭제 이벤트보다 먼저 쓰인 것이 확실할 때만 지운다(AWS에서 지우고 다시 올린 새 객체를 늦은 이벤트가 지우지 않게).
 * 한계: Lambda가 Blob을 지우기 전에 AWS에서 다시 올린 객체는 시각만으로 구분하지 못한다. 그래서 AWS가 주일 때는 꺼 둔다.
 */
public final class BlobSync {

    /** S3 PutObject 한 번으로 올릴 수 있는 최대 크기(5 GiB). 넘으면 멀티파트가 필요하다. */
    static final long MAX_SINGLE_PUT_BYTES = 5L * 1024 * 1024 * 1024;

    /** S3 객체 메타데이터에 남기는 원본 Blob ETag 키. */
    static final String SOURCE_ETAG_KEY = "srcetag";

    public enum Result {
        UPLOADED, DELETED, SKIPPED_FILTERED, SKIPPED_NOT_FOUND, SKIPPED_ORIGIN_AWS, SKIPPED_SAME_CONTENT,
        SKIPPED_BLOB_EXISTS, SKIPPED_DELETE_DISABLED, SKIPPED_TARGET_NEWER
    }

    public record SourceBlob(long size, String etag, String contentType, byte[] contentMd5,
                             Map<String, String> metadata) {
    }

    /** lastModified는 S3가 초 단위로 내림한 값이다. */
    public record TargetObject(String etag, Map<String, String> metadata, Instant lastModified) {
    }

    public interface Source {
        Optional<SourceBlob> head(String container, String blobName);

        /** 본문을 스트림으로 연다. etag가 바뀌었으면 읽는 중에 실패한다. */
        InputStream open(String container, String blobName, String etag);
    }

    public interface Target {
        Optional<TargetObject> head(String key);

        /** body는 재시도 때마다 새 스트림을 준다. 전체를 메모리에 올리지 않는다. */
        void put(String key, long size, String contentType, Map<String, String> metadata, Supplier<InputStream> body);

        void delete(String key);
    }

    private final Source source;
    private final Target target;
    private final String container;
    private final String originKey;
    private final boolean deleteEnabled;

    public BlobSync(Source source, Target target, String container, String originKey, boolean deleteEnabled) {
        this.source = source;
        this.target = target;
        this.container = container;
        this.originKey = originKey;
        this.deleteEnabled = deleteEnabled;
    }

    public Result onCreated(String eventContainer, String blobName, Logger log) {
        if (!container.equals(eventContainer)) {
            // 같은 Storage 계정에 배포 패키지 컨테이너(func-deploy)도 있다
            log.info(() -> "건너뜀(대상 컨테이너 아님): " + eventContainer);
            return Result.SKIPPED_FILTERED;
        }
        Optional<SourceBlob> found = source.head(container, blobName);
        if (found.isEmpty()) {
            log.info(() -> "건너뜀(Blob 없음): " + blobName);
            return Result.SKIPPED_NOT_FOUND;
        }
        SourceBlob blob = found.get();
        if (Env.ORIGIN_AWS.equalsIgnoreCase(value(blob.metadata(), originKey))) {
            log.info(() -> "건너뜀(출처 aws): " + blobName);
            return Result.SKIPPED_ORIGIN_AWS;
        }
        if (blob.size() > MAX_SINGLE_PUT_BYTES) {
            throw new IllegalStateException("5 GiB를 넘는 Blob은 지원하지 않는다: " + blobName);
        }

        String sourceEtag = normalizeEtag(blob.etag());
        Optional<TargetObject> existing = target.head(blobName);
        if (existing.isPresent() && sameContent(blob, sourceEtag, existing.get())) {
            log.info(() -> "건너뜀(내용 같음): " + blobName);
            return Result.SKIPPED_SAME_CONTENT;
        }

        Map<String, String> metadata = new LinkedHashMap<>();
        metadata.put(originKey.toLowerCase(), Env.ORIGIN_AZURE);
        metadata.put(SOURCE_ETAG_KEY, sourceEtag);
        target.put(blobName, blob.size(), blob.contentType(), metadata,
                () -> source.open(container, blobName, blob.etag()));
        log.info(() -> "업로드: " + blobName + " (" + blob.size() + " bytes)");
        return Result.UPLOADED;
    }

    /** @param eventTime 삭제 이벤트가 생긴 시각. 모르면 null(지우지 않는다) */
    public Result onDeleted(String eventContainer, String blobName, Instant eventTime, Logger log) {
        if (!container.equals(eventContainer)) {
            log.info(() -> "건너뜀(대상 컨테이너 아님): " + eventContainer);
            return Result.SKIPPED_FILTERED;
        }
        if (!deleteEnabled) {
            log.info(() -> "건너뜀(삭제 전파 꺼짐): " + blobName);
            return Result.SKIPPED_DELETE_DISABLED;
        }
        // 지운 뒤 같은 이름으로 다시 올렸으면 지우지 않는다. 생성 이벤트가 따로 처리한다
        if (source.head(container, blobName).isPresent()) {
            log.info(() -> "건너뜀(Blob이 다시 있음): " + blobName);
            return Result.SKIPPED_BLOB_EXISTS;
        }
        // 이미 없으면 호출하지 않는다. 버전 관리 버킷에 삭제 마커가 쌓이고 그 이벤트가 되돌아온다
        Optional<TargetObject> existing = target.head(blobName);
        if (existing.isEmpty()) {
            log.info(() -> "건너뜀(S3에 없음): " + blobName);
            return Result.SKIPPED_NOT_FOUND;
        }
        // 늦게 도착한 삭제 이벤트가 그 뒤에 쓰인 S3 객체를 지우지 않게 한다
        if (!writtenBefore(existing.get().lastModified(), eventTime)) {
            log.info(() -> "건너뜀(S3 객체가 삭제 이벤트보다 새것이거나 시각을 모름): " + blobName);
            return Result.SKIPPED_TARGET_NEWER;
        }
        target.delete(blobName);
        log.info(() -> "삭제: " + blobName);
        return Result.DELETED;
    }

    /** S3 LastModified는 초 단위로 내림돼 있어 실제 시각은 최대 1초 뒤일 수 있다. 그 1초를 더해도 이벤트보다 앞설 때만 참이다. */
    static boolean writtenBefore(Instant lastModified, Instant eventTime) {
        if (lastModified == null || eventTime == null) {
            return false;
        }
        return !lastModified.plusSeconds(1).isAfter(eventTime);
    }

    private static boolean sameContent(SourceBlob blob, String sourceEtag, TargetObject object) {
        // 이미 이 Blob 버전을 올렸다 (같은 이벤트 재전달)
        if (sourceEtag.equals(value(object.metadata(), SOURCE_ETAG_KEY))) {
            return true;
        }
        // 단일 PutObject(SSE-S3)로 올린 S3 객체의 ETag는 본문 MD5다. 멀티파트 · KMS면 달라서 그냥 다시 올린다
        if (blob.contentMd5() != null && object.etag() != null) {
            return HexFormat.of().formatHex(blob.contentMd5()).equalsIgnoreCase(normalizeEtag(object.etag()));
        }
        return false;
    }

    static String normalizeEtag(String etag) {
        return etag == null ? "" : etag.replace("\"", "").trim();
    }

    static String value(Map<String, String> map, String key) {
        if (map == null) {
            return null;
        }
        for (Map.Entry<String, String> entry : map.entrySet()) {
            if (entry.getKey().equalsIgnoreCase(key)) {
                return entry.getValue();
            }
        }
        return null;
    }
}
