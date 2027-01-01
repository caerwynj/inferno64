# Skill: Local Immich Photo Library Bridge (`immich`)

Query albums, assets, and metadata from a self-hosted Immich server on the private LAN using Inferno HTTP tools (`hget`) + `jq`.

## Configuration
Set environment variables (or read from `/usr/inferno/lib/immich.cfg`):
- `IMMICH_URL` (e.g. `http://192.168.0.201:2283`)
- `IMMICH_KEY` (Immich API key, passed as header `x-api-key`)

## Common Queries
- List albums (using host curl/python or Inferno `hget` when headers supported):
  ```sh
  os curl -sS -H "x-api-key: $IMMICH_KEY" "$IMMICH_URL/api/albums" | jq -r '.[] | .albumName'
  ```
- Get server statistics (photo/video counts & storage):
  ```sh
  os curl -sS -H "x-api-key: $IMMICH_KEY" "$IMMICH_URL/api/server/statistics" | jq '.'
  ```
- Search photos by smart/metadata query:
  ```sh
  os curl -sS -X POST -H "x-api-key: $IMMICH_KEY" -H "Content-Type: application/json" \
    -d '{"query":"MX-5","size":10}' "$IMMICH_URL/api/search/smart" | jq '.assets.items[].originalFileName'
  ```
- Download a thumbnail to `/tmp/photo.jpg` and view in `wm/gallery` or `wm/view`:
  ```sh
  os curl -sS -H "x-api-key: $IMMICH_KEY" "$IMMICH_URL/api/assets/$ASSET_ID/thumbnail" -o /tmp/photo.jpg
  ```
