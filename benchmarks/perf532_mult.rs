use odbc_engine::protocol::{
    self, decode_multi, try_encode_multi, MultiResultItem as Item, MultiResultWriter as Writer,
};
use odbc_engine::{
    protocol::{ParamValue, RowBufferEncoder},
    Result,
};
use std::{hint::black_box, time::Instant};

#[path = "../native/odbc_engine/src/engine/core/execution/bound_results.rs"]
mod bound_results;
use bound_results::BoundResults;

// Mirror the drain/decode/re-encode path at 9a72fd9. Payload creation is
// outside the timer, and we compare every byte including row counts and OUT1.
fn drain(w: &mut Writer, tail: Vec<Vec<u8>>) -> Result<()> {
    for (i, p) in tail.into_iter().enumerate() {
        if w.item_count() == 0 {
            w.reserve_similar(p.len(), 3);
        }
        w.push_result_set(p)?;
        if i % 3 == 1 {
            w.push_row_count(i as i64)?;
        }
    }
    Ok(())
}
#[inline(never)]
fn baseline(first: Vec<u8>, tail: Vec<Vec<u8>>, rc: Option<i64>) -> Result<Vec<u8>> {
    let mut w = Writer::new();
    drain(&mut w, tail)?;
    let out = [ParamValue::Integer(123)];
    if w.item_count() == 0 {
        return RowBufferEncoder::append_output_footer_result(first, &out);
    }
    let rest = decode_multi(&w.finish()?)?;
    let head = match rc {
        Some(n) => Item::RowCount(n),
        None => Item::ResultSet(first),
    };
    let mut items = Vec::with_capacity(1 + rest.len());
    items.push(head);
    items.extend(rest);
    RowBufferEncoder::append_output_footer_result(try_encode_multi(&items)?, &out)
}
#[inline(never)]
fn single_pass(first: Vec<u8>, tail: Vec<Vec<u8>>, rc: Option<i64>) -> Result<Vec<u8>> {
    let mut results = BoundResults::Single {
        body: first,
        count: rc,
    };
    for (i, p) in tail.into_iter().enumerate() {
        results.push(Item::ResultSet(p))?;
        if i % 3 == 1 {
            results.push(Item::RowCount(i as i64))?;
        }
    }
    RowBufferEncoder::append_output_footer_result(results.finish()?, &[ParamValue::Integer(123)])
}
fn main() -> Result<()> {
    for (n, len, rc) in [
        (1, 4096, None),
        (2, 256, None),
        (2, 4096, Some(-1)),
        (2, 4096, None),
        (3, 4096, None),
        (8, 4096, None),
        (32, 65536, None),
        (128, 16384, None),
    ] {
        let first = vec![42u8; if rc.is_some() { 16 } else { len }];
        let tail: Vec<_> = (1..n)
            .map(|j| {
                (0..len)
                    .map(|i| ((j * 17 + i) % 251) as u8)
                    .collect::<Vec<_>>()
            })
            .collect();
        let expected = baseline(first.clone(), tail.clone(), rc)?;
        assert_eq!(expected, single_pass(first.clone(), tail.clone(), rc)?);
        if n > 1 {
            let decoded = decode_multi(&expected)?;
            assert_eq!(decoded.len(), n + n / 3);
        }
        let repeats = (262144 / (n * len)).clamp(1, 256);
        for reverse in 0..2 {
            for pair in 0..41 {
                let mut times = [0.0; 2];
                for j in 0..2 {
                    let idx = (reverse + j + pair) % 2;
                    let inputs: Vec<_> = (0..repeats)
                        .map(|_| (first.clone(), tail.clone()))
                        .collect();
                    let mut results = Vec::with_capacity(repeats);
                    let f = if idx == 0 { baseline } else { single_pass };
                    let t = Instant::now();
                    for (a, b) in inputs {
                        results.push(black_box(f(a, b, rc)?));
                    }
                    times[idx] = t.elapsed().as_secs_f64() * 1e6 / (repeats as f64);
                    for result in results {
                        assert_eq!(expected, result);
                    }
                }
                if pair >= 6 {
                    println!("mult_{n}x{len}_{rc:?},{reverse},{},{}", times[0], times[1]);
                }
            }
        }
    }
    Ok(())
}
