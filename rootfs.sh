#!/bin/sh
set -eu

src_dir="${1:-/data}"
dst_dir="${2:-/usr/src/wordpress}"

if [ ! -d "$src_dir" ]; then
    exit 0
fi

for file in "$src_dir"/* "$src_dir"/.[!.]* "$src_dir"/..?*; do
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
        continue
    fi

    filename=$(basename "$file")
    if [ "$filename" = ".gitkeep" ]; then
        continue
    fi

    mkdir -p "$dst_dir"

    if [ ! -L "$dst_dir/$filename" ] || [ "$(readlink "$dst_dir/$filename")" != "$file" ]; then
        ln -sfn "$file" "$dst_dir/$filename"
    fi
done
