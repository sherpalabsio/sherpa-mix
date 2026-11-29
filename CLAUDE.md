# Sherpa Mix

## Settings files

- `.envrc` holds the real values (token, server addresses). Git-ignored, never commit it.
- `.envrc.example` is the committed copy of `.envrc`: identical line for line (same variables,
  order and comments), with every value left empty. Real values, secret or private, never go in
  it; hints belong in the comments. After any `.envrc` change, regenerate it:
  `sed -E 's/^(export [A-Z_]+=).*/\1/' .envrc > .envrc.example`
