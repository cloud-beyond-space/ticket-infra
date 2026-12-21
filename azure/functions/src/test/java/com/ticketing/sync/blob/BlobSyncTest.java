package com.ticketing.sync.blob;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.UncheckedIOException;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.function.Supplier;
import java.util.logging.Logger;
import org.junit.jupiter.api.Test;

class BlobSyncTest {

    private static final byte[] BODY = "poster-image-bytes".getBytes(StandardCharsets.UTF_8);
    private static final String ETAG = "\"0x8DDAAA\"";

    private final FakeSource azure = new FakeSource();
    private final FakeTarget s3 = new FakeTarget();
    private static final Instant WRITTEN = Instant.parse("2026-01-01T00:00:00Z");
    private static final Instant DELETED_LATER = WRITTEN.plusSeconds(60);

    // 삭제 전파를 켠 것(전환 뒤)과 끈 것(기본, AWS가 주 사이트)
    private final BlobSync sync = new BlobSync(azure, s3, "assets", "origin", true);
    private final BlobSync syncNoDelete = new BlobSync(azure, s3, "assets", "origin", false);
    private final Logger log = quietLogger();

    @Test
    void 새_Blob은_스트림으로_올리고_출처를_남긴다() {
        azure.blobs.put("posters/a.png", blob(Map.of(), null));

        assertEquals(BlobSync.Result.UPLOADED, sync.onCreated("assets", "posters/a.png", log));

        assertArrayEquals(BODY, s3.bodies.get("posters/a.png"));
        assertEquals("azure", s3.objects.get("posters/a.png").metadata().get("origin"));
        assertEquals("0x8DDAAA", s3.objects.get("posters/a.png").metadata().get("srcetag"));
        assertEquals("image/png", s3.contentTypes.get("posters/a.png"));
        assertEquals(List.of(ETAG), azure.openedWithEtag);
    }

    @Test
    void 출처가_aws인_Blob은_올리지_않는다() {
        azure.blobs.put("a.png", blob(Map.of("Origin", "aws"), null));

        assertEquals(BlobSync.Result.SKIPPED_ORIGIN_AWS, sync.onCreated("assets", "a.png", log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void 같은_이벤트가_다시_오면_올리지_않는다() {
        azure.blobs.put("a.png", blob(Map.of(), null));

        assertEquals(BlobSync.Result.UPLOADED, sync.onCreated("assets", "a.png", log));
        assertEquals(BlobSync.Result.SKIPPED_SAME_CONTENT, sync.onCreated("assets", "a.png", log));
        assertEquals(List.of("put:a.png"), s3.calls);
    }

    @Test
    void MD5가_S3_ETag와_같으면_올리지_않는다() throws Exception {
        byte[] md5 = MessageDigest.getInstance("MD5").digest(BODY);
        azure.blobs.put("a.png", blob(Map.of(), md5));
        s3.objects.put("a.png", new BlobSync.TargetObject("\"" + HexFormat.of().formatHex(md5) + "\"", Map.of(), WRITTEN));

        assertEquals(BlobSync.Result.SKIPPED_SAME_CONTENT, sync.onCreated("assets", "a.png", log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void 내용이_다르면_덮어쓴다() {
        azure.blobs.put("a.png", blob(Map.of(), new byte[16]));
        s3.objects.put("a.png", new BlobSync.TargetObject("\"ffff-2\"", Map.of("srcetag", "0xOLD"), WRITTEN));

        assertEquals(BlobSync.Result.UPLOADED, sync.onCreated("assets", "a.png", log));
    }

    @Test
    void 다른_컨테이너와_없어진_Blob은_건너뛴다() {
        azure.blobs.put("pkg.zip", blob(Map.of(), null));

        assertEquals(BlobSync.Result.SKIPPED_FILTERED, sync.onCreated("func-deploy", "pkg.zip", log));
        assertEquals(BlobSync.Result.SKIPPED_FILTERED, sync.onDeleted("func-deploy", "pkg.zip", DELETED_LATER, log));
        assertEquals(BlobSync.Result.SKIPPED_NOT_FOUND, sync.onCreated("assets", "gone.png", log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void 너무_큰_Blob은_실패시킨다() {
        azure.blobs.put("big.bin", new BlobSync.SourceBlob(BlobSync.MAX_SINGLE_PUT_BYTES + 1, ETAG,
                "application/octet-stream", null, Map.of()));

        assertThrows(IllegalStateException.class, () -> sync.onCreated("assets", "big.bin", log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void 삭제는_S3에_있을_때만_한다() {
        s3.objects.put("a.png", new BlobSync.TargetObject("\"x\"", Map.of(), WRITTEN));

        assertEquals(BlobSync.Result.DELETED, sync.onDeleted("assets", "a.png", DELETED_LATER, log));
        // Lambda가 지운 Blob의 삭제 이벤트, 또는 재전달
        assertEquals(BlobSync.Result.SKIPPED_NOT_FOUND, sync.onDeleted("assets", "a.png", DELETED_LATER, log));
        assertEquals(List.of("delete:a.png"), s3.calls);
    }

    @Test
    void 삭제_전파가_꺼져_있으면_지우지_않는다() {
        s3.objects.put("a.png", new BlobSync.TargetObject("\"x\"", Map.of(), WRITTEN));

        assertEquals(BlobSync.Result.SKIPPED_DELETE_DISABLED,
                syncNoDelete.onDeleted("assets", "a.png", DELETED_LATER, log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void 삭제_이벤트보다_나중에_쓰인_S3_객체는_지우지_않는다() {
        // AWS에서 지우고 다시 올린 객체. 늦게 도착한 삭제 이벤트가 지우면 안 된다
        s3.objects.put("a.png", new BlobSync.TargetObject("\"x\"", Map.of(), DELETED_LATER.plusSeconds(5)));

        assertEquals(BlobSync.Result.SKIPPED_TARGET_NEWER, sync.onDeleted("assets", "a.png", DELETED_LATER, log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void 시각을_모르면_지우지_않는다() {
        s3.objects.put("a.png", new BlobSync.TargetObject("\"x\"", Map.of(), WRITTEN));
        assertEquals(BlobSync.Result.SKIPPED_TARGET_NEWER, sync.onDeleted("assets", "a.png", null, log));

        s3.objects.put("b.png", new BlobSync.TargetObject("\"x\"", Map.of(), null));
        assertEquals(BlobSync.Result.SKIPPED_TARGET_NEWER, sync.onDeleted("assets", "b.png", DELETED_LATER, log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void S3_시각은_초_단위_내림이라_같은_초면_지우지_않는다() {
        Instant event = Instant.parse("2026-01-01T00:00:05.300Z");

        assertTrue(BlobSync.writtenBefore(Instant.parse("2026-01-01T00:00:04Z"), event));
        // 실제로는 00:00:05.9 에 쓰였을 수 있다
        assertFalse(BlobSync.writtenBefore(Instant.parse("2026-01-01T00:00:05Z"), event));
        assertFalse(BlobSync.writtenBefore(Instant.parse("2026-01-01T00:00:06Z"), event));
    }

    @Test
    void 다시_올라온_Blob은_지우지_않는다() {
        azure.blobs.put("a.png", blob(Map.of(), null));
        s3.objects.put("a.png", new BlobSync.TargetObject("\"x\"", Map.of(), WRITTEN));

        assertEquals(BlobSync.Result.SKIPPED_BLOB_EXISTS, sync.onDeleted("assets", "a.png", DELETED_LATER, log));
        assertTrue(s3.calls.isEmpty());
    }

    @Test
    void ETag_따옴표를_뗀다() {
        assertEquals("0x8DDAAA", BlobSync.normalizeEtag(ETAG));
        assertEquals("", BlobSync.normalizeEtag(null));
    }

    private static BlobSync.SourceBlob blob(Map<String, String> metadata, byte[] md5) {
        return new BlobSync.SourceBlob(BODY.length, ETAG, "image/png", md5, metadata);
    }

    private static Logger quietLogger() {
        Logger logger = Logger.getAnonymousLogger();
        logger.setUseParentHandlers(false);
        return logger;
    }

    private static final class FakeSource implements BlobSync.Source {
        final Map<String, BlobSync.SourceBlob> blobs = new HashMap<>();
        final List<String> openedWithEtag = new ArrayList<>();

        @Override
        public Optional<BlobSync.SourceBlob> head(String container, String blobName) {
            return Optional.ofNullable(blobs.get(blobName));
        }

        @Override
        public InputStream open(String container, String blobName, String etag) {
            openedWithEtag.add(etag);
            return new ByteArrayInputStream(BODY);
        }
    }

    private static final class FakeTarget implements BlobSync.Target {
        final Map<String, BlobSync.TargetObject> objects = new HashMap<>();
        final Map<String, byte[]> bodies = new HashMap<>();
        final Map<String, String> contentTypes = new HashMap<>();
        final List<String> calls = new ArrayList<>();

        @Override
        public Optional<BlobSync.TargetObject> head(String key) {
            return Optional.ofNullable(objects.get(key));
        }

        @Override
        public void put(String key, long size, String contentType, Map<String, String> metadata,
                        Supplier<InputStream> body) {
            calls.add("put:" + key);
            try (InputStream in = body.get()) {
                bodies.put(key, in.readAllBytes());
            } catch (IOException e) {
                throw new UncheckedIOException(e);
            }
            contentTypes.put(key, contentType);
            objects.put(key, new BlobSync.TargetObject("\"etag\"", metadata, WRITTEN));
        }

        @Override
        public void delete(String key) {
            calls.add("delete:" + key);
            objects.remove(key);
        }
    }
}
