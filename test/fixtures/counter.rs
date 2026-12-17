#![no_std]

#[panic_handler]
fn panic(_info: &core::panic::PanicInfo) -> ! {
    loop {}
}

static mut COUNT: i32 = 0;

#[no_mangle]
pub extern "C" fn get() -> i32 {
    unsafe { COUNT }
}

#[no_mangle]
pub extern "C" fn increment() -> i32 {
    unsafe {
        COUNT += 1;
        COUNT
    }
}

#[no_mangle]
pub extern "C" fn reset() -> i32 {
    unsafe {
        COUNT = 0;
        COUNT
    }
}
