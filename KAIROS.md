# KAIROS

KAIROS is an independent, local-first development fork of [OpenStrap Edge](https://github.com/OpenStrap/edge), with the original upstream authors, license (AGPL-3.0), integrations and data format retained. No affiliation with WHOOP or Apple.

## Development package 0.14.1 (87)

- The owner-approved white K monogram on black is the primary iPhone, iPad and Watch app icon. The inverse image is the optional alternate iOS icon.
- The iPhone and Watch display names are KAIROS. The existing `com.sebastiandb101.vital` identifier and its Watch/widget children remain unchanged to avoid a separate installation and data container.
- The Spanish-first, dark-first Home uses the actual derived sleep, recovery and activity data; empty measurements remain empty. The unboxed dials keep full details one tap away; the dashboard also shows the recorded overnight RMSSD (HRV) when available. Screenshots from test fixtures are rendered by the real UI in CI, and never represent the owner's health data.
- The Watch is currently a phone-synchronized glance; independent Watch workout recording is not delivered in this build.
- The build artifacts remain unsigned. Signing, physical-device installation and all hardware functionality still require end-to-end verification.

See the repository's original licensing files for upstream attribution and rights. Existing OpenStrap backup format and integration identifiers remain unchanged.
