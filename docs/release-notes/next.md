## Infrastructure

- **Every build carries its own agterm-server** (#903). A build between releases installs the agterm-server built from
  its own commit, versioned `<line>.0-agw.g<commit>`, instead of the last release's; no intermediate server releases are
  published any more.

## Store

What's new since 0.49.3
