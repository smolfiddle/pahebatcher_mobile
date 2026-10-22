# Spec: Atomic Segment Writes + Checksum Resume

**ID:** CONCEPT-005
**Date:** 2026-10-22
**Novelty:** Standard pattern, well-implemented
**Status:** Production-proven (PaheBatcher Mobile)

---

## 1. Problem

File downloads interrupted by process kill can leave **corrupt partial
files** at the final path. Resume logic sees "file exists" and skips the
segment — but the file is incomplete or corrupted.

**Root cause:** Direct writes to the target filename. Process kill during
write leaves a partial file that looks valid.

## 2. Solution

**Atomic write pattern:** Write to `.tmp`, flush to disk, then `rename()`
to final path. Rename is atomic on POSIX — either the old file exists
completely or the new file exists completely. Never a partial state.

**Checksum validation:** Record SHA-256 of each segment. On resume,
re-download any segment whose checksum doesn't match.

## 3. Implementation

### 3.1 Atomic Write

```dart
Future<SegmentRecord> writeSegment(int index, List<int> bytes) async {
  final target = segmentFile(index);      // seg_000001.ts
  final temp = tempSegmentFile(index);    // seg_000001.ts.tmp

  final handle = await temp.open(mode: FileMode.write);
  try {
    await handle.writeFrom(bytes);
    await handle.flush();               // Force to disk
  } finally {
    await handle.close();
  }

  await temp.rename(target.path);        // Atomic on POSIX

  return SegmentRecord(
    index: index,
    bytes: bytes.length,
    sha256: sha256.convert(bytes).toString(),
    state: SegmentState.done,
  );
}
```

### 3.2 Manifest

```json
{
  "taskId": "uuid",
  "playlistHash": "sha256-of-fingerprint",
  "totalSegments": 342,
  "segments": [
    {
      "index": 0,
      "state": "done",
      "sha256": "a1b2c3...",
      "bytes": 481203
    }
  ],
  "updatedAt": "2026-01-01T12:00:00Z"
}
```

### 3.3 Resume Validation

```dart
Future<List<int>> missingOrCorrupt(SegmentManifest manifest) async {
  final pending = <int>[];
  for (var i = 0; i < manifest.totalSegments; i++) {
    final record = manifest.segments[i];
    final file = segmentFile(i);

    if (record == null || record.state != SegmentState.done || !await file.exists()) {
      pending.add(i);
      continue;
    }

    // Validate checksum
    final digest = sha256.convert(await file.readAsBytes()).toString();
    if (digest != record.sha256) {
      pending.add(i);  // Corrupt: re-download
    }
  }
  return pending;
}
```

### 3.4 Serialized Manifest Writes

Concurrent workers writing the manifest can lose records. Serialize through
a writer queue with synchronous snapshots:

```dart
Future<void> writeManifest(SegmentManifest manifest) {
  // Snapshot SYNCHRONOUSLY before any await
  final payload = jsonEncode(manifest.toJson());

  final run = _manifestChain.then((_) => _writeBytes(payload));
  _manifestChain = run.then<void>((_) {}, onError: (_) {});
  return run;
}
```

## 4. Atomicity Guarantees

| Operation | Guarantee |
| :--- | :--- |
| `writeSegment` | Atomic (tmp + rename) |
| `writeManifest` | Atomic (tmp + rename) |
| Process kill during write | `.tmp` file left behind; final path unchanged |
| Process kill after rename | Complete segment at final path |
| Crash between segments | Resume downloads only missing/corrupt |

## 5. Edge Cases

| Case | Handling |
| :--- | :--- |
| Kill during `.tmp` write | `.tmp` left behind; final path unchanged |
| Kill after rename | Complete segment at final path |
| Corrupt segment (bit rot) | Checksum mismatch → re-download |
| Truncated segment | Checksum mismatch → re-download |
| Missing segment | Not in manifest → re-download |
| Manifest corruption | JSON parse error → re-initialize |
| Concurrent workers | Serialized manifest writes (single writer queue) |

## 6. Use Cases Beyond This App

1. **Any file downloader** (wget, aria2, curl --continue)
2. **Database write-ahead logs** (SQLite WAL, PostgreSQL WAL)
3. **Package managers** (npm, pip verify checksums)
4. **Build systems** (Bazel CAS for artifacts)
5. **Sync engines** (rsync, syncthing)
6. **Version control** (Git object store)

## 7. Performance Notes

| Metric | Value |
| :--- | :--- |
| Write overhead | +1 rename per segment (~0.1ms) |
| Checksum cost | SHA-256 of 500KB ≈ 2ms |
| Manifest write | Serialized, coalesced |
| Resume scan | O(n) checksum validation |

## 8. References

- POSIX rename atomicity: https://man7.org/linux/man-pages/man2/rename.2.html
- SQLite WAL mode: https://www.sqlite.org/wal.html
- Git object store: https://git-scm.com/book/en/v2/Git-Internals-Git-Objects
- PaheBatcher implementation: `lib/data/storage/segment_store.dart`
