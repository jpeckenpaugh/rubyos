// no_std WebAssembly wrapper around ldlt-ttt (MIT, Copyright (c) 2026 Jarad
// Peckenpaugh), pinned to jpeckenpaugh/ldlt-games commit
// b4209a380f4143dd8d58ea401ad258f11056790c. The game logic is unchanged; this
// only exposes one best-of-one match as C ABI functions for RubyOS.
//
// Build, in a crate with `ldlt-ttt` as a path dependency and this file as its
// cdylib:
//   rustc --target wasm32-unknown-unknown ... (or cargo build --release)

#![no_std]

use core::panic::PanicInfo;
use ldlt_ttt::{Action, Game, Mark, MatchStatus, Reject};

#[panic_handler]
fn panic(_info: &PanicInfo) -> ! {
    loop {}
}

static mut GAME: Option<Game> = None;

fn game() -> &'static mut Game {
    unsafe {
        let slot = &mut *core::ptr::addr_of_mut!(GAME);
        if slot.is_none() {
            if let Ok(initial) = Game::new(1) {
                *slot = Some(initial);
            }
        }
        match slot.as_mut() {
            Some(game) => game,
            None => panic!("cannot start ldlt-ttt"),
        }
    }
}

fn reject_code(reject: Reject) -> i32 {
    match reject {
        Reject::MatchOver => 1,
        Reject::RoundOver => 2,
        Reject::RoundInProgress => 3,
        Reject::OutOfRange => 4,
        Reject::Occupied => 5,
    }
}

#[no_mangle]
pub extern "C" fn reset() -> i32 {
    match game().apply(Action::Reset) {
        Ok(()) => 0,
        Err(reject) => reject_code(reject),
    }
}

#[no_mangle]
pub extern "C" fn place(square: i32) -> i32 {
    if !(0..=8).contains(&square) {
        return 4;
    }
    match game().apply(Action::Place(square as u8)) {
        Ok(()) => 0,
        Err(reject) => reject_code(reject),
    }
}

#[no_mangle]
pub extern "C" fn cell(square: i32) -> i32 {
    if !(0..=8).contains(&square) {
        return 0;
    }
    match game().round().cell(square as u8) {
        Some(Mark::X) => 1,
        Some(Mark::O) => 2,
        None => 0,
    }
}

#[no_mangle]
pub extern "C" fn winner() -> i32 {
    match game().status() {
        MatchStatus::InProgress => 0,
        MatchStatus::XWins => 1,
        MatchStatus::OWins => 2,
        MatchStatus::Draw => 3,
    }
}
