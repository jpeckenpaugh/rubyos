FROM alpine:3
# virtio-gpu and QXL: graphics cards without the Bochs interface, as a PC's (tools/qemu-pc.sh)
RUN apk add --no-cache qemu-system-x86_64 qemu-ui-curses ovmf qemu-hw-display-virtio-gpu qemu-hw-display-virtio-gpu-pci \
  qemu-hw-display-qxl
