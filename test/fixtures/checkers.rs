// no_std WebAssembly wrapper around ldlt-checkers (MIT, Copyright (c) 2026
// Jarad Peckenpaugh), pinned to jpeckenpaugh/ldlt-games commit
// b4209a380f4143dd8d58ea401ad258f11056790c (crate ldlt-checkers 0.1.3). The
// rules and alpha-beta search are unchanged; this only exposes one game state
// and deterministic search/state helpers through C ABI functions for RubyOS.
//
// Build, in a temporary crate with `ldlt-checkers` as a path dependency and
// this file as its cdylib:
//   cargo build --release --target wasm32-unknown-unknown
//
// The 32 playable squares are indexed 0..31 as in ldlt-checkers:
//   piece: 0 empty, 1 red man, 2 red king, -1 black man, -2 black king.
//   turn: 1 red, -1 black.
//   winner: 0 ongoing, 1 red, 2 black, 3 draw.
//   moves are packed: from | (to << 8) | (captured << 16) | (is_jump << 24),
//   with captured 0xFF for a step; legal(i) and ai_move() return -1 if none.

#![cfg_attr(target_family = "wasm", no_std)]

use ldlt_checkers::{
    CheckersState, Difficulty, BLACK_MAN, EMPTY, PLAYER_BLACK, PLAYER_RED, RED_MAN, TurnRecord,
};

#[cfg(target_family = "wasm")]
#[panic_handler]
fn panic(_info: &core::panic::PanicInfo) -> ! {
    loop {}
}

static mut STATE: CheckersState = CheckersState::new_const();
static mut LAST_HOPS: [u8; 8] = [0; 8];
static mut LAST_HOP_LEN: i32 = 0;
static mut LAST_IS_JUMP: i32 = 0;

fn state() -> &'static mut CheckersState {
    unsafe { &mut *core::ptr::addr_of_mut!(STATE) }
}

fn difficulty(value: i32) -> Difficulty {
    Difficulty::from_i32(value)
}

fn in_range(square: i32) -> bool {
    (0..32).contains(&square)
}

fn pack_move(from: i32, to: i32, captured: i32, is_jump: bool) -> i32 {
    from | (to << 8) | (captured << 16) | ((is_jump as i32) << 24)
}

fn save_turn(record: TurnRecord) {
    unsafe {
        let hops = &mut *core::ptr::addr_of_mut!(LAST_HOPS);
        *hops = record.hops;
        *core::ptr::addr_of_mut!(LAST_HOP_LEN) = record.hop_len as i32;
        *core::ptr::addr_of_mut!(LAST_IS_JUMP) = record.is_jump as i32;
    }
}

// Restores a fresh game: returns 0.
#[no_mangle]
pub extern "C" fn reset() -> i32 {
    state().reset();
    0
}

// Installs one of the crate's documented test positions for rule checks:
//   0 fresh game; 1 red multi-jump mandatory capture; 2 red crowning jump;
//   3 black multi-jump AI. Returns 0, or 1 for an unknown scenario.
#[no_mangle]
pub extern "C" fn scenario(id: i32) -> i32 {
    let s = state();
    s.reset();
    match id {
        0 => {}
        1 => {
            s.board = [EMPTY; 32];
            // Red man 22 jumps 17 to 13, then 9 to 6; Red man 27 must wait.
            s.board[22] = RED_MAN;
            s.board[27] = RED_MAN;
            s.board[17] = BLACK_MAN;
            s.board[9] = BLACK_MAN;
            s.turn = PLAYER_RED;
        }
        2 => {
            s.board = [EMPTY; 32];
            // Red man 9 jumps Black man 5 to 0 (king row) and is crowned.
            s.board[9] = RED_MAN;
            s.board[5] = BLACK_MAN;
            s.board[4] = BLACK_MAN;
            s.turn = PLAYER_RED;
        }
        3 => {
            s.board = [EMPTY; 32];
            // Black man 6 jumps Red man 10 to 15, then Red man 18 to 22.
            s.board[6] = BLACK_MAN;
            s.board[10] = RED_MAN;
            s.board[18] = RED_MAN;
            s.board[31] = RED_MAN;
            s.turn = PLAYER_BLACK;
        }
        _ => return 1,
    }
    0
}

// Raw piece code on a playable square, or 0 when out of range.
#[no_mangle]
pub extern "C" fn piece(square: i32) -> i32 {
    if !in_range(square) {
        return 0;
    }
    state().board[square as usize] as i32
}

// 1 red to move, -1 black to move.
#[no_mangle]
pub extern "C" fn turn() -> i32 {
    state().turn as i32
}

// 0 ongoing, 1 red wins, 2 black wins, 3 draw.
#[no_mangle]
pub extern "C" fn winner() -> i32 {
    state().winner as i32
}

#[no_mangle]
pub extern "C" fn move_count() -> i32 {
    state().move_count as i32
}

#[no_mangle]
pub extern "C" fn half_moves() -> i32 {
    state().half_moves_no_progress as i32
}

// Square a multi-jump must continue from, or -1 when none is required.
#[no_mangle]
pub extern "C" fn must_continue() -> i32 {
    match state().must_continue_from {
        Some(square) => square as i32,
        None => -1,
    }
}

// Deterministic 32-bit FNV-1a state hash, returned as signed i32.
#[no_mangle]
pub extern "C" fn state_hash() -> i32 {
    state().state_hash() as i32
}

#[no_mangle]
pub extern "C" fn legal_count() -> i32 {
    state().legal_moves().len as i32
}

// Packed legal move at index, or -1 when out of range.
#[no_mangle]
pub extern "C" fn legal(index: i32) -> i32 {
    let moves = state().legal_moves();
    if index < 0 || index as usize >= moves.len {
        return -1;
    }
    let m = moves.moves[index as usize];
    pack_move(
        m.from as i32,
        m.to as i32,
        m.captured as i32,
        m.is_jump,
    )
}

// Applies one hop. Result codes:
//   0 illegal move; 1 out of range; 2 game already over;
//   3 valid step; 4 valid step that crowns (turn complete);
//   5 valid jump, turn complete; 6 valid jump that crowns (turn complete);
//   7 valid jump, same piece must continue from `to`.
#[no_mangle]
pub extern "C" fn apply(from: i32, to: i32) -> i32 {
    if !in_range(from) || !in_range(to) {
        return 1;
    }
    let s = state();
    if s.winner != 0 {
        return 2;
    }
    let result = s.apply_hop(from as u8, to as u8);
    if !result.valid {
        return 0;
    }
    if result.is_jump {
        if result.crowned {
            6
        } else if result.can_continue_jump {
            7
        } else {
            5
        }
    } else if result.crowned {
        4
    } else {
        3
    }
}

// Best single hop from alpha-beta minimax; 0 Easy (2 ply), 1 Medium (4 ply),
// 2 Hard (6 ply plus quiescence), other values map to Medium as in the crate.
// seed 0 derives the jitter/tie-break seed from the state hash.
// Returns a packed move without changing the state, or -1 if no move exists.
#[no_mangle]
pub extern "C" fn ai_move(difficulty_value: i32, seed: i32) -> i32 {
    let s = state();
    match ldlt_checkers::select_best_move(s, difficulty(difficulty_value), seed as u32) {
        Some(m) => pack_move(
            m.from as i32,
            m.to as i32,
            m.captured as i32,
            m.is_jump,
        ),
        None => -1,
    }
}

// Plays one complete AI turn (including jump chains) and records its hop path.
// Returns the number of recorded squares (0 if the game is over, otherwise
// 2..8). Unknown difficulty values map to Medium as in the crate.
#[no_mangle]
pub extern "C" fn ai_turn(difficulty_value: i32) -> i32 {
    let record = ldlt_checkers::select_full_ai_turn(state(), difficulty(difficulty_value));
    save_turn(record);
    record.hop_len as i32
}

// Recorded square at index in the last ai_turn hop path, or -1.
#[no_mangle]
pub extern "C" fn ai_hop(index: i32) -> i32 {
    unsafe {
        let len = *core::ptr::addr_of!(LAST_HOP_LEN);
        if index < 0 || index >= len {
            return -1;
        }
        let hops = &*core::ptr::addr_of!(LAST_HOPS);
        hops[index as usize] as i32
    }
}

#[no_mangle]
pub extern "C" fn ai_is_jump() -> i32 {
    unsafe { *core::ptr::addr_of!(LAST_IS_JUMP) }
}
