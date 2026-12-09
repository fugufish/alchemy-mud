# Alchemy Web

Export `SECRET_KEY_BASE` before starting the web plugin locally. It must be at
least 64 bytes; for example:

```sh
export SECRET_KEY_BASE="$(openssl rand -base64 48)"
```
