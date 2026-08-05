#!/bin/bash
set -e

# ==== Config ====
ZIP_URL="https://github.com/parhampahlevann/backhoule/releases/latest/download/backhaul-core.zip"
DEST_DIR="/root"
ZIP_NAME="backhaul-core.zip"

echo "Downloading file..."
curl -L -o "$DEST_DIR/$ZIP_NAME" "$ZIP_URL"

if [ ! -s "$DEST_DIR/$ZIP_NAME" ]; then
    echo "Error: download failed or file is empty."
    exit 1
fi

echo "Extracting file..."
if ! command -v unzip &> /dev/null; then
    echo "unzip not found, installing..."
    apt update -y && apt install -y unzip
fi

unzip -o "$DEST_DIR/$ZIP_NAME" -d "$DEST_DIR/"
rm "$DEST_DIR/$ZIP_NAME"

echo "Setting execute permissions..."
cd "$DEST_DIR/backhaul-core"
chmod +x backhaul.sh backhaul_premium

echo ""
echo "Download and setup completed successfully."
echo "To run it, execute the following command manually:"
echo ""
echo "    cd $DEST_DIR/backhaul-core && bash backhaul.sh"
echo ""
