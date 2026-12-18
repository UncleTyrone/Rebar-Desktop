//! Windows resources for rebar.exe, written as a `.res` file by hand (no resource
//! compiler and no extra crate needed: `rc.exe` is not on `PATH` outside a Developer
//! prompt, and the build is `--locked`).
//!
//! * `RT_GROUP_ICON` 1 + `RT_ICON` 1..n: `launcher/ui/Rebar.ico` (16..256 px). Group 1 is
//!   the lowest id, so it is the icon Explorer, the taskbar and Alt-Tab show, and what
//!   `LoadIconW(instance, 1)` loads.
//! * `RT_VERSION` 1: ProductName / FileDescription / InternalName / OriginalFilename are Rebar.
//!
//! The `.res` is handed to `link.exe` (MSVC), which converts it with `cvtres`.

use std::path::Path;
use std::{fs, io};

const RT_ICON: u16 = 3;
const RT_GROUP_ICON: u16 = 14;
const RT_VERSION: u16 = 16;
/// English (United States); the version block's language/codepage is 0409/04B0 (Unicode).
const LANG: u16 = 0x0409;

/// Product strings shown in Explorer's Details tab and by `GetFileVersionInfo`.
pub struct Identity<'a> {
    pub product_name: &'a str,
    pub file_description: &'a str,
    pub internal_name: &'a str,
    pub original_filename: &'a str,
    pub company_name: &'a str,
    pub legal_copyright: &'a str,
    pub version: &'a str,
}

/// Builds the `.res` for `icon` and `identity` and writes it to `out`.
pub fn write_res(icon: &Path, identity: &Identity, out: &Path) -> io::Result<()> {
    let ico = fs::read(icon)?;
    let frames = parse_ico(&ico)?;

    let mut res = Vec::new();
    // The empty 32-byte entry every .res starts with.
    res.extend_from_slice(&[
        0, 0, 0, 0, 0x20, 0, 0, 0, 0xFF, 0xFF, 0, 0, 0xFF, 0xFF, 0, 0,
    ]);
    res.extend_from_slice(&[0; 16]);

    let mut group = Vec::new();
    group.extend_from_slice(&0u16.to_le_bytes());
    group.extend_from_slice(&1u16.to_le_bytes());
    group.extend_from_slice(&(frames.len() as u16).to_le_bytes());
    for (n, frame) in frames.iter().enumerate() {
        let id = n as u16 + 1;
        entry(&mut res, RT_ICON, id, frame.data);
        group.extend_from_slice(&[frame.width, frame.height, frame.colors, 0]);
        group.extend_from_slice(&frame.planes.to_le_bytes());
        group.extend_from_slice(&frame.bits.to_le_bytes());
        group.extend_from_slice(&(frame.data.len() as u32).to_le_bytes());
        group.extend_from_slice(&id.to_le_bytes());
    }
    entry(&mut res, RT_GROUP_ICON, 1, &group);
    entry(&mut res, RT_VERSION, 1, &version_info(identity));
    fs::write(out, res)
}

struct Frame<'a> {
    width: u8,
    height: u8,
    colors: u8,
    planes: u16,
    bits: u16,
    data: &'a [u8],
}

fn parse_ico(ico: &[u8]) -> io::Result<Vec<Frame<'_>>> {
    let bad = || io::Error::new(io::ErrorKind::InvalidData, "Rebar.ico is not a valid icon");
    let word = |at: usize| -> io::Result<u16> {
        let b = ico.get(at..at + 2).ok_or_else(bad)?;
        Ok(u16::from_le_bytes([b[0], b[1]]))
    };
    let dword = |at: usize| -> io::Result<usize> {
        let b = ico.get(at..at + 4).ok_or_else(bad)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as usize)
    };
    if word(0)? != 0 || word(2)? != 1 {
        return Err(bad());
    }
    let count = word(4)? as usize;
    let mut frames = Vec::with_capacity(count);
    for n in 0..count {
        let at = 6 + n * 16;
        let (size, offset) = (dword(at + 8)?, dword(at + 12)?);
        let data = ico.get(offset..offset + size).ok_or_else(bad)?;
        frames.push(Frame {
            width: ico[at],
            height: ico[at + 1],
            colors: ico[at + 2],
            planes: word(at + 4)?,
            bits: word(at + 6)?,
            data,
        });
    }
    if frames.is_empty() {
        return Err(bad());
    }
    Ok(frames)
}

/// One resource entry with a numeric type and name.
fn entry(res: &mut Vec<u8>, kind: u16, id: u16, data: &[u8]) {
    res.extend_from_slice(&(data.len() as u32).to_le_bytes());
    res.extend_from_slice(&32u32.to_le_bytes()); // header size
    for ordinal in [kind, id] {
        res.extend_from_slice(&0xFFFFu16.to_le_bytes());
        res.extend_from_slice(&ordinal.to_le_bytes());
    }
    res.extend_from_slice(&0u32.to_le_bytes()); // data version
    // MOVEABLE | PURE | DISCARDABLE (what rc.exe writes for icons; harmless for the rest).
    res.extend_from_slice(&0x1030u16.to_le_bytes());
    res.extend_from_slice(&LANG.to_le_bytes());
    res.extend_from_slice(&0u32.to_le_bytes()); // version
    res.extend_from_slice(&0u32.to_le_bytes()); // characteristics
    res.extend_from_slice(data);
    pad4(res);
}

fn pad4(v: &mut Vec<u8>) {
    while !v.len().is_multiple_of(4) {
        v.push(0);
    }
}

fn utf16z(s: &str) -> Vec<u8> {
    s.encode_utf16()
        .chain([0])
        .flat_map(u16::to_le_bytes)
        .collect()
}

/// A `VS_VERSIONINFO` node: header, key, value, children (each DWORD aligned).
fn node(key: &str, value: &[u8], value_len: u16, text: bool, children: &[Vec<u8>]) -> Vec<u8> {
    let mut n = vec![0, 0]; // wLength, patched below
    n.extend_from_slice(&value_len.to_le_bytes());
    n.extend_from_slice(&u16::from(text).to_le_bytes());
    n.extend_from_slice(&utf16z(key));
    pad4(&mut n);
    n.extend_from_slice(value);
    pad4(&mut n);
    for child in children {
        n.extend_from_slice(child);
        pad4(&mut n);
    }
    let len = n.len() as u16;
    n[..2].copy_from_slice(&len.to_le_bytes());
    n
}

/// The four numbers of `VS_FIXEDFILEINFO`: the numeric parts of the version in order, words skipped,
/// so `1.2.5-rc.1` is 1.2.5.1 and `1.2.4-amd` is 1.2.4.0.
fn version_numbers(version: &str) -> [u16; 4] {
    let mut out = [0u16; 4];
    let numbers = version.split(['.', '-', '+']).filter_map(|part| part.parse::<u16>().ok());
    for (slot, n) in out.iter_mut().zip(numbers) {
        *slot = n;
    }
    out
}

fn version_info(id: &Identity) -> Vec<u8> {
    let [a, b, c, d] = version_numbers(id.version);
    // VS_FIXEDFILEINFO: signature, struct version, file/product version, masks, flags,
    // OS (VOS_NT_WINDOWS32), type (VFT_APP), subtype, date.
    let mut fixed = Vec::new();
    for dword in [
        0xFEEF04BDu32,
        0x0001_0000,
        (u32::from(a) << 16) | u32::from(b),
        (u32::from(c) << 16) | u32::from(d),
        (u32::from(a) << 16) | u32::from(b),
        (u32::from(c) << 16) | u32::from(d),
        0x3F,
        0,
        0x0004_0004,
        1,
        0,
        0,
        0,
    ] {
        fixed.extend_from_slice(&dword.to_le_bytes());
    }

    let strings: Vec<Vec<u8>> = [
        ("CompanyName", id.company_name),
        ("FileDescription", id.file_description),
        ("FileVersion", id.version),
        ("InternalName", id.internal_name),
        ("LegalCopyright", id.legal_copyright),
        ("OriginalFilename", id.original_filename),
        ("ProductName", id.product_name),
        ("ProductVersion", id.version),
    ]
    .iter()
    .map(|(key, value)| {
        let chars = value.encode_utf16().count() as u16 + 1;
        node(key, &utf16z(value), chars, true, &[])
    })
    .collect();
    let table = node("040904B0", &[], 0, true, &strings);
    let string_info = node("StringFileInfo", &[], 0, true, &[table]);
    let translation = node("Translation", &[0x09, 0x04, 0xB0, 0x04], 4, false, &[]);
    let var_info = node("VarFileInfo", &[], 0, true, &[translation]);
    node(
        "VS_VERSION_INFO",
        &fixed,
        fixed.len() as u16,
        false,
        &[string_info, var_info],
    )
}
