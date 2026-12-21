package com.ticketing.sync;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import com.azure.storage.blob.BlobUrlParts;
import java.time.Instant;
import org.junit.jupiter.api.Test;

class EventGridEventsTest {

    @Test
    void Key_Vault_이벤트를_읽는다() {
        EventGridEvents.Event event = EventGridEvents.parse("""
                {
                  "id": "00eccf70-95a7-4e7c-8299-2eb17ee9ad64",
                  "topic": "/subscriptions/x/resourceGroups/rg/providers/Microsoft.KeyVault/vaults/sample-kv",
                  "subject": "app--jwt",
                  "eventType": "Microsoft.KeyVault.SecretNewVersionCreated",
                  "eventTime": "2026-01-01T00:00:00.0000000Z",
                  "data": {
                    "Id": "https://sample-kv.vault.azure.net/secrets/app--jwt/ee059b2bb5bc48398a53b168c6cdcb10",
                    "VaultName": "sample-kv",
                    "ObjectType": "Secret",
                    "ObjectName": "app--jwt",
                    "Version": "ee059b2bb5bc48398a53b168c6cdcb10",
                    "NBF": null,
                    "EXP": null
                  },
                  "dataVersion": "1",
                  "metadataVersion": "1"
                }
                """);

        assertEquals("Microsoft.KeyVault.SecretNewVersionCreated", event.type());
        assertEquals(Instant.parse("2026-01-01T00:00:00Z"), event.time());
        assertEquals("app--jwt", event.requiredDataString("ObjectName"));
        assertEquals("sample-kv", event.requiredDataString("vaultname"));
        assertNull(event.dataString("NBF"));
        assertThrows(IllegalArgumentException.class, () -> event.requiredDataString("EXP"));
    }

    @Test
    void CloudEvents_스키마의_Blob_이벤트를_읽는다() {
        EventGridEvents.Event event = EventGridEvents.parse("""
                {
                  "specversion": "1.0",
                  "type": "Microsoft.Storage.BlobCreated",
                  "source": "/subscriptions/x/resourceGroups/rg/providers/Microsoft.Storage/storageAccounts/acct",
                  "id": "9aeb0fdf-c01e-0131-0922-9eb54906e209",
                  "subject": "blobServices/default/containers/assets/blobs/posters/a.png",
                  "data": {
                    "api": "PutBlob",
                    "eTag": "0x8D76C39E4407333",
                    "contentLength": 30699,
                    "url": "https://acct.blob.core.windows.net/assets/posters/a.png"
                  }
                }
                """);

        assertEquals("Microsoft.Storage.BlobCreated", event.type());
        assertNull(event.time()); // time 필드가 없는 이벤트
        BlobUrlParts parts = BlobUrlParts.parse(event.requiredDataString("url"));
        assertEquals("acct.blob.core.windows.net", parts.getHost());
        assertEquals("assets", parts.getBlobContainerName());
        assertEquals("posters/a.png", parts.getBlobName());
    }

    @Test
    void URL에_인코딩된_이름은_풀어서_읽는다() {
        BlobUrlParts parts = BlobUrlParts.parse(
                "https://acct.blob.core.windows.net/assets/posters/%ED%8F%AC%EC%8A%A4%ED%84%B0%201.png");
        assertEquals("posters/포스터 1.png", parts.getBlobName());
    }

    @Test
    void 잘못된_이벤트는_거부한다() {
        assertThrows(IllegalArgumentException.class, () -> EventGridEvents.parse(""));
        assertThrows(IllegalArgumentException.class, () -> EventGridEvents.parse("[]"));
        assertThrows(IllegalArgumentException.class, () -> EventGridEvents.parse("{\"id\":\"1\"}"));
        assertThrows(IllegalArgumentException.class, () -> EventGridEvents.parse("{not json"));
    }
}
