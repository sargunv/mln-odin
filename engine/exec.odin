package mln_engine

// Where the engine's work runs: the thread pool and its task groups
// (exec_pool.odin), the run loop's queue (exec_queue.odin), the queue that
// wakes a host's loop (exec_event_queue.odin), named threads
// (exec_thread.odin) and what a panic on one of them reports
// (exec_panic.odin).
