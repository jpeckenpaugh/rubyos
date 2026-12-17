/* ARM Hello World for RubyOS's nested ARM CPU emulator.
 *
 * Authored for RubyOS (no third-party code); the repository LICENSE applies.
 * It is a static ARM EABI Linux user-mode executable that uses raw syscalls
 * (write = 4, exit = 1) so the same artifact also runs under QEMU user-mode.
 *
 * Build from the repository root with Debian's arm-linux-gnueabi binutils:
 *   docker run --rm -v "$PWD":/app -w /app ruby:3.4-slim sh -c \
 *     'apt-get update -qq && apt-get install -y -qq gcc-arm-linux-gnueabi >/dev/null &&
 *      arm-linux-gnueabi-as -march=armv5te -o /tmp/hello.o test/fixtures/hello.S &&
 *      arm-linux-gnueabi-ld -z max-page-size=0x1000 -T test/fixtures/hello.ld \
 *        --strip-all -o test/fixtures/hello.elf /tmp/hello.o'
 */
    .arm
    .syntax unified

    .section .text
    .global _start
_start:
    mov r0, #1                  @ fd = stdout
    ldr r1, message_pointer     @ address of the message in .rodata
    mov r2, #(message_end - message)
    mov r7, #4                  @ Linux ARM EABI __NR_write
    svc #0

    mov r0, #0                  @ exit status 0
    mov r7, #1                  @ Linux ARM EABI __NR_exit
    svc #0

message_pointer:
    .word message

    .section .rodata
message:
    .ascii "Hello from ARM on RubyOS!\n"
message_end:
