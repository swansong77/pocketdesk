use qrcode::render::unicode;
use qrcode::{Color, QrCode};

/// Generates a crisp branded PocketDesk RGBA8888 icon (`size` x `size`):
/// dark slate squircle background with sky-blue (`#38BDF8`) monitor & pointer accent.
pub fn generate_branded_icon_rgba(size: u32) -> Vec<u8> {
    let s = size.max(16) as usize;
    let mut buf = vec![0u8; s * s * 4];
    let sf = s as f32;

    for y in 0..s {
        for x in 0..s {
            let nx = (x as f32 + 0.5) / sf;
            let ny = (y as f32 + 0.5) / sf;

            // Squircle / rounded rect mask (radius 0.22)
            let r = 0.22f32;
            let dx = (nx - 0.5).abs() - (0.5 - r);
            let dy = (ny - 0.5).abs() - (0.5 - r);
            let dist = if dx > 0.0 && dy > 0.0 {
                (dx * dx + dy * dy).sqrt() - r
            } else {
                dx.max(dy) - r
            };

            let idx = (y * s + x) * 4;
            if dist > 0.015 {
                // Transparent outside
                continue;
            }

            // Anti-aliased outer edge alpha
            let alpha = ((0.015 - dist) / 0.03).clamp(0.0, 1.0);
            let a_u8 = (alpha * 255.0).round() as u8;

            // Deep dark gradient background (#0B111B -> #111A29)
            let mut cr = (11.0 + ny * 9.0) as u8;
            let mut cg = (17.0 + ny * 12.0) as u8;
            let mut cb = (27.0 + ny * 18.0) as u8;

            // Subtle sky-blue outer rim highlight
            if dist > -0.04 {
                cr = 56;
                cg = 189;
                cb = 248;
            }

            // Monitor bezel (x: 0.16..0.84, y: 0.20..0.68)
            let in_outer_mon = (0.16..=0.84).contains(&nx) && (0.20..=0.68).contains(&ny);
            let in_inner_mon = (0.22..=0.78).contains(&nx) && (0.26..=0.62).contains(&ny);
            let in_stand_stem = (0.45..=0.55).contains(&nx) && (0.68..=0.77).contains(&ny);
            let in_stand_base = (0.33..=0.67).contains(&nx) && (0.76..=0.82).contains(&ny);

            if in_outer_mon && !in_inner_mon {
                cr = 56;
                cg = 189;
                cb = 248;
            } else if in_inner_mon {
                cr = 18;
                cg = 34;
                cb = 56;
                // Crisp pointer triangle inside screen
                let px = nx - 0.36;
                let py = ny - 0.33;
                if px >= 0.0 && py >= 0.0 && py <= 0.22 && px <= py * 0.72 {
                    cr = 248;
                    cg = 250;
                    cb = 252;
                }
            } else if in_stand_stem || in_stand_base {
                cr = 125;
                cg = 211;
                cb = 252;
            }

            buf[idx] = cr;
            buf[idx + 1] = cg;
            buf[idx + 2] = cb;
            buf[idx + 3] = a_u8;
        }
    }
    buf
}

/// Generates a monochrome white-on-transparent template icon (`size` x `size` RGBA)
/// suitable for the macOS menu bar (`NSImage.setTemplate(true)`).
pub fn generate_template_menubar_icon_rgba(size: u32) -> Vec<u8> {
    let s = size.max(18) as usize;
    let mut buf = vec![0u8; s * s * 4];
    let sf = s as f32;

    for y in 0..s {
        for x in 0..s {
            let nx = (x as f32 + 0.5) / sf;
            let ny = (y as f32 + 0.5) / sf;

            let in_outer = (0.10..=0.90).contains(&nx) && (0.16..=0.70).contains(&ny);
            let in_inner = (0.20..=0.80).contains(&nx) && (0.26..=0.60).contains(&ny);
            let in_stem = (0.43..=0.57).contains(&nx) && (0.70..=0.81).contains(&ny);
            let in_base = (0.28..=0.72).contains(&nx) && (0.80..=0.88).contains(&ny);

            // Pointer arrow glyph inside screen
            let px = nx - 0.36;
            let py = ny - 0.31;
            let in_cursor = px >= 0.0 && py >= 0.0 && py <= 0.22 && px <= py * 0.78;

            if (in_outer && !in_inner) || in_stem || in_base || in_cursor {
                let idx = (y * s + x) * 4;
                buf[idx] = 0;
                buf[idx + 1] = 0;
                buf[idx + 2] = 0;
                buf[idx + 3] = 255;
            }
        }
    }
    buf
}

/// Renders a QR payload into crisp RGBA8888 pixels with a 4-module white quiet zone.
pub fn render_qr_rgba(payload: &str, target_px: u32) -> anyhow::Result<(u32, u32, Vec<u8>)> {
    let code = QrCode::new(payload.as_bytes())?;
    let mods = code.width();
    let quiet = 4usize;
    let total_mods = mods + quiet * 2;
    let scale = (target_px as usize / total_mods).max(2);
    let dim = total_mods * scale;
    let mut buf = vec![255u8; dim * dim * 4];

    for my in 0..mods {
        for mx in 0..mods {
            if code[(mx, my)] == Color::Dark {
                let px0 = (mx + quiet) * scale;
                let py0 = (my + quiet) * scale;
                for dy in 0..scale {
                    let row = (py0 + dy) * dim;
                    for dx in 0..scale {
                        let off = (row + px0 + dx) * 4;
                        buf[off] = 7;
                        buf[off + 1] = 8;
                        buf[off + 2] = 11;
                        buf[off + 3] = 255;
                    }
                }
            }
        }
    }

    Ok((dim as u32, dim as u32, buf))
}

/// Formats a compact terminal ASCII QR string (helper for logs/fallback).
#[allow(dead_code)]
pub fn render_qr_terminal(payload: &str) -> anyhow::Result<String> {
    let code = QrCode::new(payload.as_bytes())?;
    Ok(code
        .render::<unicode::Dense1x2>()
        .dark_color(unicode::Dense1x2::Light)
        .light_color(unicode::Dense1x2::Dark)
        .build())
}

/// Encodes an RGBA8888 buffer into a valid PNG byte stream (pure Rust, stored DEFLATE).
pub fn encode_rgba_to_png(width: u32, height: u32, rgba: &[u8]) -> Vec<u8> {
    let mut raw = Vec::with_capacity((width as usize * 4 + 1) * height as usize);
    let row_bytes = width as usize * 4;
    for y in 0..height as usize {
        raw.push(0); // Filter type 0 (None)
        let start = y * row_bytes;
        raw.extend_from_slice(&rgba[start..start + row_bytes]);
    }

    // Wrap raw scanlines in valid uncompressed zlib stream (RFC 1950 / 1951).
    let mut zlib = Vec::with_capacity(raw.len() + 64);
    zlib.push(0x78);
    zlib.push(0x01);
    let mut offset = 0usize;
    while offset < raw.len() {
        let chunk_len = (raw.len() - offset).min(65535);
        let is_final = if offset + chunk_len >= raw.len() { 1u8 } else { 0u8 };
        zlib.push(is_final);
        let len_u16 = chunk_len as u16;
        zlib.extend_from_slice(&len_u16.to_le_bytes());
        zlib.extend_from_slice(&(!len_u16).to_le_bytes());
        zlib.extend_from_slice(&raw[offset..offset + chunk_len]);
        offset += chunk_len;
    }
    let adler = adler32(&raw);
    zlib.extend_from_slice(&adler.to_be_bytes());

    let mut png = Vec::with_capacity(zlib.len() + 128);
    png.extend_from_slice(&[137, 80, 78, 71, 13, 10, 26, 10]);

    let mut ihdr = Vec::with_capacity(13);
    ihdr.extend_from_slice(&width.to_be_bytes());
    ihdr.extend_from_slice(&height.to_be_bytes());
    ihdr.push(8); // bit depth
    ihdr.push(6); // RGBA
    ihdr.push(0); // compression
    ihdr.push(0); // filter
    ihdr.push(0); // interlace
    write_png_chunk(&mut png, *b"IHDR", &ihdr);
    write_png_chunk(&mut png, *b"IDAT", &zlib);
    write_png_chunk(&mut png, *b"IEND", &[]);
    png
}

fn write_png_chunk(out: &mut Vec<u8>, tag: [u8; 4], data: &[u8]) {
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(&tag);
    out.extend_from_slice(data);
    let mut crc_data = Vec::with_capacity(4 + data.len());
    crc_data.extend_from_slice(&tag);
    crc_data.extend_from_slice(data);
    out.extend_from_slice(&crc32(&crc_data).to_be_bytes());
}

fn crc32(bytes: &[u8]) -> u32 {
    let mut crc = 0xFFFF_FFFFu32;
    for &b in bytes {
        crc ^= b as u32;
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xEDB8_8320 & mask);
        }
    }
    !crc
}

fn adler32(bytes: &[u8]) -> u32 {
    let mut s1 = 1u32;
    let mut s2 = 0u32;
    for &b in bytes {
        s1 = (s1 + b as u32) % 65521;
        s2 = (s2 + s1) % 65521;
    }
    (s2 << 16) | s1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn generates_icon_qr_and_valid_png() {
        let icon = generate_branded_icon_rgba(64);
        assert_eq!(icon.len(), 64 * 64 * 4);

        let tmpl = generate_template_menubar_icon_rgba(36);
        assert_eq!(tmpl.len(), 36 * 36 * 4);
        assert!(tmpl.chunks_exact(4).any(|px| px[3] == 255));

        let (w, h, qr_rgba) = render_qr_rgba(r#"{"v":1,"host_id":"test"}"#, 240).unwrap();
        assert_eq!(w, h);
        assert!(w >= 100);
        assert_eq!(qr_rgba.len(), (w as usize) * (h as usize) * 4);

        let png = encode_rgba_to_png(64, 64, &icon);
        assert!(png.starts_with(&[137, 80, 78, 71, 13, 10, 26, 10]));
        assert_eq!(&png[12..16], b"IHDR");
    }
}
