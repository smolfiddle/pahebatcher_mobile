# Spec: Playlist Fingerprint + Drift Detection

**ID:** CONCEPT-003
**Date:** 2026-10-22
**Novelty:** Novel application of content-addressable storage to HLS playlist drift
**Status:** Production-proven (PaheBatcher Mobile)

---

## 1. Problem

HLS CDNs rotate segments and media playlists. A naive resume checks
"file exists" and reuses old segments — but those segments may come from a
**different playlist generation**. Result: corrupt MP4, wrong episode content,
or mixed timestamps.

**Example scenario:**
1. Download starts, segments 0-100 of Playlist A
2. Process killed
3. CDN rotates to Playlist B (different segment URLs, same count)
4. Resume reuses segments 0-100 from Playlist A
5. Downloads segments 101-200 from Playlist B
6. Assembled MP4 is corrupt (mixed generations)

## 2. Solution

Compute a **fingerprint** of the playlist's identity (not content). On
resume, compare fingerprints. If they differ, **reset the segment store**
and start clean. Reliability beats preserving partial progress from a
different playlist.

### Content-Addressable Principle

This is a **content-addressable storage (CAS)** pattern applied to HLS
playlists. The fingerprint is a CAS key derived from the playlist's
structural identity (not its bytes).

## 3. Fingerprint Components

```dart
String playlistFingerprint(HlsPlan plan) {
  final buffer = StringBuffer()
    ..write(plan.mediaSequence)      // Playlist version
    ..write('|')
    ..write(plan.segmentCount)       // Segment count
    ..write('|')
    ..write(plan.keyUri?.host ?? '') // Key host
    ..write(plan.keyUri?.path ?? '') // Key path
    ..write('|');

  // Segment paths ONLY — exclude query tokens
  for (final segment in plan.segments) {
    buffer
      ..write(segment.host)
      ..write(segment.path)
      ..write(',');
  }

  return sha256.convert(buffer.toString().codeUnits).toString();
}
```

### Critical Design Rules

| Rule | Rationale |
| :--- | :--- |
| **Include host** | Same path on different CDN edge = different content |
| **Exclude query tokens** | Token rotation must NOT invalidate resume |
| **Include media sequence** | Playlist version changes = drift |
| **Include key path** | Encryption key change = drift |
| **Exclude segment bytes** | We want identity, not content (CAS key, not checksum) |

## 4. Storage Schema

```json
{
  "taskId": "uuid",
  "playlistHash": "sha256-of-fingerprint",
  "totalSegments": 342,
  "segments": [
    { "index": 0, "state": "done", "sha256": "...", "bytes": 481203 },
    { "index": 1, "state": "done", "sha256": "...", "bytes": 479911 }
  ],
  "updatedAt": "2026-01-01T12:00:00Z"
}
```

## 5. Resume Algorithm

```
resolve fresh plan from stream URL
compute fingerprint = hash(plan)

if manifest exists:
  if manifest.playlistHash == fingerprint:
    // Same playlist: resume normally
    reuse manifest
  else if manifest.playlistHash == null and manifest.totalSegments == plan.segmentCount:
    // Legacy manifest (no fingerprint): trust if count matches
    adopt fingerprint, reuse manifest
  else:
    // Drift detected: reset
    delete all segment files
    delete manifest
    start clean
else:
  // First run
  create manifest with fingerprint
```

## 6. Edge Cases

| Case | Handling |
| :--- | :--- |
| Query token rotation | Ignored (paths only in fingerprint) |
| CDN edge rotation (different host) | Detected (host in fingerprint) |
| Segment count change | Detected (count in fingerprint) |
| Media sequence bump | Detected (sequence in fingerprint) |
| Encryption key change | Detected (key path in fingerprint) |
| Legacy manifest (no fingerprint) | Adopt fingerprint if count matches |
| Empty playlist | Reject (invalid plan) |

## 7. Use Cases Beyond This App

1. **Any HLS/DASH client** (video players, streaming apps)
2. **CDN rotation detection** in load balancers
3. **Build artifact verification** (Bazel uses CAS for this)
4. **Distributed cache invalidation** (detect upstream content changes)
5. **Sync engines** (detect when remote content changed)
6. **Package managers** (detect when upstream package changed)

## 8. Comparison to Alternatives

| Approach | Problem |
| :--- | :--- |
| File-exists check | Reuses wrong segments after rotation |
| Byte-count check | Same count, different content |
| URL comparison | Token rotation false-positives |
| **Playlist fingerprint** | **Detects structural change, ignores token rotation** |

## 9. References

- Content-addressable storage: https://en.wikipedia.org/wiki/Content-addressable_storage
- HLS spec (RFC 8216): https://tools.ietf.org/html/rfc8216
- Git Merkle trees (CAS for source code)
- PaheBatcher implementation: `lib/data/repositories/download_repository.dart` (HlsPlanFingerprint extension)
