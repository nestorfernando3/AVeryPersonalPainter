//! Copy-on-Write (CoW) LZ4 compressed tile undo/redo history manager (ADR-0006 & Issue #12).
//! Phase A frozen public contract — Worker 3 (`v1-doc-history`) implements full budget management,
//! FIFO pruning, tile-level delta helpers, and thorough unit tests.

use std::collections::VecDeque;

use crate::snapshot::UndoDelta;

/// Default RAM budget ceiling for CoW LZ4 tile history (~1.5 GiB per ADR-0006).
pub const DEFAULT_UNDO_BUDGET_BYTES: usize = 1536 * 1024 * 1024;
/// Minimum guaranteed history depth target (≥ 50 discrete actions per Issue #12).
pub const MIN_UNDO_STEPS_TARGET: usize = 50;

/// Discrete action CoW LZ4 undo/redo stack.
#[derive(Debug)]
pub struct UndoHistory {
    undo_stack: VecDeque<UndoDelta>,
    redo_stack: Vec<UndoDelta>,
    budget_bytes: usize,
    total_bytes: usize,
}

impl Default for UndoHistory {
    fn default() -> Self {
        Self::new(DEFAULT_UNDO_BUDGET_BYTES)
    }
}

impl UndoHistory {
    pub fn new(budget_bytes: usize) -> Self {
        Self {
            undo_stack: VecDeque::new(),
            redo_stack: Vec::new(),
            budget_bytes: budget_bytes.max(1024 * 1024),
            total_bytes: 0,
        }
    }

    pub fn push(&mut self, delta: UndoDelta) {
        self.clear_redo();
        let bytes = delta.estimated_bytes();
        self.undo_stack.push_back(delta);
        self.total_bytes = self.total_bytes.saturating_add(bytes);
        self.enforce_budget();
    }

    pub fn pop_undo(&mut self) -> Option<UndoDelta> {
        let delta = self.undo_stack.pop_back()?;
        self.total_bytes = self.total_bytes.saturating_sub(delta.estimated_bytes());
        Some(delta)
    }

    pub fn push_redo(&mut self, delta: UndoDelta) {
        self.total_bytes = self.total_bytes.saturating_add(delta.estimated_bytes());
        self.redo_stack.push(delta);
    }

    pub fn pop_redo(&mut self) -> Option<UndoDelta> {
        let delta = self.redo_stack.pop()?;
        self.total_bytes = self.total_bytes.saturating_sub(delta.estimated_bytes());
        Some(delta)
    }

    pub fn push_undo_without_clearing_redo(&mut self, delta: UndoDelta) {
        self.total_bytes = self.total_bytes.saturating_add(delta.estimated_bytes());
        self.undo_stack.push_back(delta);
        self.enforce_budget();
    }

    pub fn clear(&mut self) {
        self.undo_stack.clear();
        self.redo_stack.clear();
        self.total_bytes = 0;
    }

    pub fn clear_redo(&mut self) {
        for d in self.redo_stack.drain(..) {
            self.total_bytes = self.total_bytes.saturating_sub(d.estimated_bytes());
        }
    }

    pub fn can_undo(&self) -> bool {
        !self.undo_stack.is_empty()
    }

    pub fn can_redo(&self) -> bool {
        !self.redo_stack.is_empty()
    }

    pub fn undo_len(&self) -> usize {
        self.undo_stack.len()
    }

    pub fn redo_len(&self) -> usize {
        self.redo_stack.len()
    }

    pub fn total_bytes(&self) -> u64 {
        self.total_bytes as u64
    }

    pub fn budget_bytes(&self) -> usize {
        self.budget_bytes
    }

    fn enforce_budget(&mut self) {
        while self.total_bytes > self.budget_bytes && self.undo_stack.len() > 1 {
            if let Some(oldest) = self.undo_stack.pop_front() {
                self.total_bytes = self.total_bytes.saturating_sub(oldest.estimated_bytes());
            }
        }
    }
}
