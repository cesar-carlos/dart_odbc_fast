use crate::protocol::{MultiResultItem, MultiResultWriter};
use crate::Result;

/// Bound queries keep their original single-result framing unless SQLMoreResults
/// yields another item. In that case emit the initial row count or cursor once.
pub(super) enum BoundResults {
    Single { body: Vec<u8>, count: Option<i64> },
    Multiple(MultiResultWriter),
}

impl BoundResults {
    pub(super) fn push(&mut self, item: MultiResultItem) -> Result<()> {
        let writer = match self {
            Self::Multiple(writer) => writer,
            Self::Single { body, count } => {
                // Reserve the sizes we know plus a small OUT1 trailer. Do not
                // multiply a potentially large first result by a guessed batch size.
                let first = if count.is_some() { 8 } else { body.len() };
                let next = match &item {
                    MultiResultItem::ResultSet(bytes) => bytes.len(),
                    MultiResultItem::RowCount(_) => 8,
                };
                const ITEM_HEADERS_AND_FOOTER: usize = 2 * 5 + 32;
                const MAX_RESERVATION: usize = 8 * 1024 * 1024;
                let capacity = first
                    .saturating_add(next)
                    .saturating_add(ITEM_HEADERS_AND_FOOTER);
                let mut writer = MultiResultWriter::with_capacity(capacity.min(MAX_RESERVATION));
                match count {
                    Some(n) => writer.push_row_count(*n)?,
                    None => writer.push_result_set(std::mem::take(body))?,
                }
                Self::append(&mut writer, item)?;
                *self = Self::Multiple(writer);
                return Ok(());
            }
        };
        Self::append(writer, item)
    }

    fn append(writer: &mut MultiResultWriter, item: MultiResultItem) -> Result<()> {
        match item {
            MultiResultItem::ResultSet(bytes) => writer.push_result_set(bytes),
            MultiResultItem::RowCount(n) => writer.push_row_count(n),
        }
    }

    pub(super) fn finish(self) -> Result<Vec<u8>> {
        match self {
            Self::Single { body, .. } => Ok(body),
            Self::Multiple(writer) => writer.finish(),
        }
    }
}
