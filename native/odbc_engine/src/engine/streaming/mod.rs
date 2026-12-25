//! Cursor/batch streaming and multi-result wire framing.
//!
//! Submodules:
//! - [`columns`]: shared column metadata for streaming cursors
//! - [`chunk`]: chunk copy/take helpers and [`StreamCopyResult`]
//! - [`worker`]: [`StreamingExecutor`] and background worker threads
//! - [`multi_result`]: multi-result ODBC drive + framed wire items
//! - [`state`]: consumer-facing stream state machines (memory/file-backed)

mod batched_fetch;
mod chunk;
mod columns;
mod multi_result;
mod state;
mod worker;

#[cfg(test)]
mod tests;

pub use chunk::StreamCopyResult;
#[cfg(feature = "block-cursor-fetch")]
pub(crate) use chunk::MAX_RETAINED_BATCH_CAPACITY;
pub use multi_result::{
    start_multi_async_stream, start_multi_async_stream_pooled,
    start_multi_async_stream_pooled_with_params, start_multi_async_stream_with_params,
    start_multi_batched_stream, start_multi_batched_stream_pooled,
    start_multi_batched_stream_pooled_with_params, start_multi_batched_stream_with_params,
    MULTI_STREAM_ITEM_TAG_RESULT_SET, MULTI_STREAM_ITEM_TAG_RESULT_SET_BATCH,
    MULTI_STREAM_ITEM_TAG_ROW_COUNT,
};
pub use state::{
    AsyncStreamStatus, AsyncStreamingState, BatchedStreamingState, StreamState, StreamingState,
};
pub use worker::StreamingExecutor;

/// Use the same binding rules for single and multi-result streaming, even
/// when a NULL marker requires descriptions from the prepared statement.
fn execute_stream_cursor<'a, S: odbc_api::handles::AsStatementRef>(
    conn: &odbc_api::Connection<'static>,
    stmt: &'a mut odbc_api::Prepared<S>,
    params: &[crate::protocol::ParamValue],
    inference_unavailable: bool,
) -> crate::error::Result<Option<odbc_api::CursorImpl<odbc_api::handles::StatementRef<'a>>>> {
    use crate::engine::dbms_info::bind_connection_inputs;
    use crate::error::OdbcError;
    use crate::protocol::param_values_to_input_params_with_descriptions;

    if params.is_empty() {
        return stmt.execute(()).map_err(OdbcError::from);
    }
    let inputs = if inference_unavailable {
        None
    } else {
        crate::handles::prepared_params_for_cache(params)?
    };
    let inputs = match inputs {
        Some(inputs) => inputs,
        None => {
            let descriptions = stmt
                .parameter_descriptions()
                .map_err(OdbcError::from)?
                .collect::<std::result::Result<Vec<_>, _>>()
                .map_err(OdbcError::from)?;
            param_values_to_input_params_with_descriptions(params, &descriptions)?
        }
    };
    let inputs = bind_connection_inputs(conn, inputs)?;
    stmt.execute(inputs.as_slice()).map_err(OdbcError::from)
}
