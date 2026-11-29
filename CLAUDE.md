# Sherpa Mix

## Settings files

- `.envrc` holds the real values (token, server addresses). Git-ignored, never commit it.
- `.envrc.example` is the committed template. Keep the two in sync: whenever a variable is
  added, renamed or removed in `.envrc`, make the same change in `.envrc.example`, with a
  made-up example value and a short comment. Never put real values in the example.
