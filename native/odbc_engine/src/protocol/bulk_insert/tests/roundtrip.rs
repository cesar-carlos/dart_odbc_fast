use super::{
    bulk_rows_from_vecs, parse_bulk_insert_payload, serialize_bulk_insert_payload, BulkColumnData,
    BulkColumnSpec, BulkColumnType, BulkInsertPayload,
};
use crate::protocol::BulkCellBytes;

#[test]
fn should_copy_only_the_requested_slice_when_owning_bulk_bytes() {
    let storage = std::sync::Arc::from([0xaa, 0, 0xff, 0, 0xbb]);
    let cell = BulkCellBytes::from_arc_slice(storage, 1, 3);
    let expected: &[u8] = &[0, 0xff, 0];
    assert_eq!(cell, *expected);
    assert_eq!(expected, cell);
    assert_eq!(cell, [0, 0xff, 0]);
    assert_eq!(cell.as_ref(), expected);
    assert_eq!(cell.to_vec(), expected);
    assert_eq!(cell.into_owned().as_ref(), expected);
}

#[test]
fn should_isolate_owned_bulk_cells_when_the_source_buffer_changes() {
    let mut source = vec![1, 0, 255];
    let copied = BulkCellBytes::from(source.as_slice());
    source[0] = 42;
    let moved = BulkCellBytes::from(source);
    assert_eq!(&copied[..], &[1, 0, 255]);
    assert_eq!(&moved[..], &[42, 0, 255]);
}

#[test]
fn should_retain_variable_cells_after_input_is_overwritten_and_dropped() {
    let payload = BulkInsertPayload {
        table: "owned".into(),
        columns: vec![BulkColumnSpec {
            name: "text".into(),
            col_type: BulkColumnType::Text,
            nullable: false,
            max_len: 16,
        }],
        row_count: 2,
        column_data: vec![BulkColumnData::Text {
            rows: bulk_rows_from_vecs(vec![b"first".to_vec(), "caf\u{e9}".as_bytes().to_vec()]),
            max_len: 16,
            null_bitmap: None,
        }],
    };
    for mut wire in [
        serialize_bulk_insert_payload(&payload).expect("legacy"),
        super::serialize_bulk_insert_payload_v2(&payload).expect("v2"),
    ] {
        let parsed = parse_bulk_insert_payload(&wire).expect("parse");
        wire.fill(0);
        drop(wire);
        let BulkColumnData::Text { rows, .. } = &parsed.column_data[0] else {
            panic!("expected text");
        };
        assert_eq!(rows[0].as_slice(), b"first");
        assert_eq!(rows[1].as_slice(), "caf\u{e9}".as_bytes());
        assert_eq!(parsed.table, "owned");
    }
}

#[test]
fn test_bulk_insert_parse_roundtrip_i32() {
    let payload = BulkInsertPayload {
        table: "t".to_string(),
        columns: vec![BulkColumnSpec {
            name: "a".to_string(),
            col_type: BulkColumnType::I32,
            nullable: false,
            max_len: 0,
        }],
        row_count: 2,
        column_data: vec![BulkColumnData::I32 {
            values: vec![1, 2],
            null_bitmap: None,
        }],
    };
    let enc = serialize_bulk_insert_payload(&payload).unwrap();
    let dec = parse_bulk_insert_payload(&enc).unwrap();
    assert_eq!(dec.table, "t");
    assert_eq!(dec.columns.len(), 1);
    assert_eq!(dec.columns[0].name, "a");
    assert!(!dec.columns[0].nullable);
    assert_eq!(dec.row_count, 2);
    match &dec.column_data[0] {
        BulkColumnData::I32 {
            values,
            null_bitmap,
        } => {
            assert_eq!(values.as_slice(), &[1, 2]);
            assert!(null_bitmap.is_none());
        }
        _ => panic!("expected I32"),
    }
}
#[test]
fn test_bulk_insert_parse_roundtrip_i32_nullable() {
    let payload = BulkInsertPayload {
        table: "t".to_string(),
        columns: vec![BulkColumnSpec {
            name: "a".to_string(),
            col_type: BulkColumnType::I32,
            nullable: true,
            max_len: 0,
        }],
        row_count: 3,
        column_data: vec![BulkColumnData::I32 {
            values: vec![1, 0, 3],
            null_bitmap: Some(vec![0b010]),
        }],
    };
    let enc = serialize_bulk_insert_payload(&payload).unwrap();
    let dec = parse_bulk_insert_payload(&enc).unwrap();
    assert_eq!(dec.row_count, 3);
    match &dec.column_data[0] {
        BulkColumnData::I32 {
            values,
            null_bitmap,
        } => {
            assert_eq!(values.as_slice(), &[1, 0, 3]);
            assert_eq!(null_bitmap.as_deref(), Some(&[0b010][..]));
        }
        _ => panic!("expected I32"),
    }
}
#[test]
fn test_bulk_insert_parse_roundtrip_text() {
    let payload = BulkInsertPayload {
        table: "t".to_string(),
        columns: vec![BulkColumnSpec {
            name: "x".to_string(),
            col_type: BulkColumnType::Text,
            nullable: false,
            max_len: 10,
        }],
        row_count: 2,
        column_data: vec![BulkColumnData::Text {
            rows: bulk_rows_from_vecs(vec![b"hi".to_vec(), b"world".to_vec()]),
            max_len: 10,
            null_bitmap: None,
        }],
    };
    let enc = serialize_bulk_insert_payload(&payload).unwrap();
    let dec = parse_bulk_insert_payload(&enc).unwrap();
    assert_eq!(dec.table, "t");
    match &dec.column_data[0] {
        BulkColumnData::Text { rows, max_len, .. } => {
            assert_eq!(*max_len, 10);
            assert_eq!(rows[0], b"hi");
            assert_eq!(rows[1], b"world");
        }
        _ => panic!("expected Text"),
    }
}
