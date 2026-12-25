use std::hint::black_box;
use std::time::Instant;

fn main() {
    let rev = std::env::args().len() > 1;
    for pair in [
        [0xd800, 0x41],
        [0xd800, 0xd800],
        [0xdfff, 0xdc00],
        [0xdbff, 0xdfff],
        [0xd800, 0xdc00],
    ] {
        let mut v = vec![];
        alternative(&mut v, &pair);
        assert_eq!(v, String::from_utf16_lossy(&pair).as_bytes());
    }
    let mut all = Vec::new();
    for x in 0..=u16::MAX {
        all.push(x);
        all.push(65);
    }
    let mut v = vec![];
    alternative(&mut v, &all);
    assert_eq!(v, String::from_utf16_lossy(&all).as_bytes());
    for (kind, s) in [
        ("ascii", "order total 1234"),
        ("accent", "São Paulo, ação e café"),
        ("mixed", "ação 🙂 1234567890"),
        ("cjk", "你好世界東京日本語"),
        ("emoji", "🌱🙂🐱💡"),
    ] {
        for size in [1, 64] {
            let src = s.repeat(size);
            let input = src.encode_utf16().collect::<Vec<u16>>();
            let count = 524288 / src.len();
            let mut out = Vec::with_capacity(count * src.len());
            for i in 0..41 {
                for j in 0..2 {
                    let sel = (i + j + rev as usize) % 2;
                    out.clear();
                    let t = Instant::now();
                    if sel == 0 {
                        for _ in 0..count {
                            append_utf8(&mut out, black_box(&input));
                        }
                    } else {
                        for _ in 0..count {
                            alternative(&mut out, black_box(&input));
                        }
                    }
                    let ns = t.elapsed().as_nanos() as f64 / count as f64;
                    assert_eq!(out.len(), src.len() * count);
                    assert!(out
                        .chunks_exact(src.len())
                        .all(|cell| cell == src.as_bytes()));
                    if i >= 6 {
                        println!("{kind}_{size},{sel},{ns:.4}");
                    }
                }
            }
        }
    }
}
