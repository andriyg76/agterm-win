## Fixes

- **A session that ends on agterm-server ends at once on the iPhone.** After `exit` or Ctrl+D the phone could show
  "Reconnecting…" and an error before saying that the session ended, since the server still listed it for up to a second
  or two.
- **Pairing an iPhone no longer fails now and then on Windows.** Saving the paired phone could fail while another
  program held its file for a moment; agterm now waits that moment out.

## Infrastructure

- **Every build carries its own agterm-server** (#903). A build between releases installs the agterm-server built from
  its own commit, versioned `<line>.0-agw.g<commit>`, instead of the last release's; no intermediate server releases are
  published any more.

## Store

What's new since 0.49.3
