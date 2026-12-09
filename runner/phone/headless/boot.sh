#!/bin/sh
set -eu

if [ "$#" -lt 1 ] || [ "$#" -gt 3 ]; then
    echo 'Usage: sh boot.sh RUNTIME_DIRECTORY [CPU_CORES] [MEMORY_MIB]' >&2
    exit 2
fi

cores=${2:-2}
memory=${3:-1536}
case "$cores" in
    [1-8]) ;;
    *) echo 'Choose between 1 and 8 CPU cores.' >&2; exit 2 ;;
esac
case "$memory" in
    ''|*[!0-9]*|0*) echo 'Choose 768 to 4096 MiB of RAM.' >&2; exit 2 ;;
esac
if [ "${#memory}" -gt 4 ] || [ "$memory" -lt 768 ] || [ "$memory" -gt 4096 ]; then
    echo 'Choose 768 to 4096 MiB of RAM.' >&2
    exit 2
fi

cd "$1"
for file in kernel initramfs root.qcow2; do
    if [ ! -r "$file" ]; then
        echo "Missing runtime file: $file" >&2
        exit 2
    fi
done

exec qemu-system-aarch64 \
    -machine virt -cpu max -accel tcg,thread=multi -smp "$cores" -m "$memory" \
    -kernel kernel -initrd initramfs -append 'root=/dev/vda rootfstype=ext4 rw console=ttyAMA0' \
    -drive file=root.qcow2,if=none,id=root,format=qcow2 \
    -device virtio-blk-pci,drive=root \
    -netdev user,id=net,hostfwd=tcp:127.0.0.1:9731-:9731 \
    -device virtio-net-pci,netdev=net \
    -display none -monitor none -serial stdio
