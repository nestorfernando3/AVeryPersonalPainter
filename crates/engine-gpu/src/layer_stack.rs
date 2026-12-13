//! Non-empty layer stack enforcing the studio invariant `len >= 1` and `active_index < len`.
//!
//! By making empty layer stacks unrepresentable at the type level, `active()` and `active_mut()`
//! can never panic even after failed document loads or structural undo/redo transitions.

use std::collections::HashMap;
use std::hash::Hash;
use std::ops::{Index, IndexMut};

use thiserror::Error;

/// Error returned when attempting to construct or reconcile a [`LayerStack`] with invalid invariants.
#[derive(Copy, Clone, Debug, PartialEq, Eq, Error)]
pub enum LayerStackError {
    #[error("layer stack must contain at least one layer")]
    Empty,
    #[error("active_layer_index {active_index} out of bounds for {len} layer(s)")]
    ActiveIndexOutOfBounds { active_index: usize, len: usize },
}

/// Ordered bottom-to-top stack of layers guaranteed to hold at least 1 layer
/// with `active_index < len` at all times.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LayerStack<T> {
    items: Vec<T>,
    active_index: usize,
}

impl<T> LayerStack<T> {
    /// Create a new single-layer stack with `active_index == 0`.
    pub fn new(first: T) -> Self {
        Self {
            items: vec![first],
            active_index: 0,
        }
    }

    /// Construct a [`LayerStack`] from a non-empty `Vec<T>` and an in-bounds `active_index`.
    pub fn try_from_vec(items: Vec<T>, active_index: usize) -> Result<Self, LayerStackError> {
        if items.is_empty() {
            return Err(LayerStackError::Empty);
        }
        if active_index >= items.len() {
            return Err(LayerStackError::ActiveIndexOutOfBounds {
                active_index,
                len: items.len(),
            });
        }
        Ok(Self {
            items,
            active_index,
        })
    }

    /// Number of layers in the stack (always `>= 1`).
    #[inline]
    pub fn len(&self) -> usize {
        self.items.len()
    }

    /// Always returns `false` because [`LayerStack`] enforces non-emptiness.
    #[inline]
    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    /// Zero-based index of the currently active layer (guaranteed `< self.len()`).
    #[inline]
    pub fn active_index(&self) -> usize {
        self.active_index
    }

    /// Immutable reference to the currently active layer (guaranteed infallible).
    #[inline]
    pub fn active(&self) -> &T {
        debug_assert!(!self.items.is_empty() && self.active_index < self.items.len());
        &self.items[self.active_index]
    }

    /// Mutable reference to the currently active layer (guaranteed infallible).
    #[inline]
    pub fn active_mut(&mut self) -> &mut T {
        debug_assert!(!self.items.is_empty() && self.active_index < self.items.len());
        &mut self.items[self.active_index]
    }

    #[inline]
    pub fn as_slice(&self) -> &[T] {
        &self.items
    }

    #[inline]
    pub fn get(&self, idx: usize) -> Option<&T> {
        self.items.get(idx)
    }

    #[inline]
    pub fn get_mut(&mut self, idx: usize) -> Option<&mut T> {
        self.items.get_mut(idx)
    }

    #[inline]
    pub fn iter(&self) -> std::slice::Iter<'_, T> {
        self.items.iter()
    }

    #[inline]
    pub fn iter_mut(&mut self) -> std::slice::IterMut<'_, T> {
        self.items.iter_mut()
    }

    /// Layers strictly below the active layer (in bottom-to-top order).
    #[inline]
    pub fn below_active(&self) -> &[T] {
        &self.items[..self.active_index]
    }

    /// Layers strictly above the active layer (in bottom-to-top order).
    #[inline]
    pub fn above_active(&self) -> &[T] {
        &self.items[self.active_index + 1..]
    }

    #[inline]
    pub fn position<P>(&self, predicate: P) -> Option<usize>
    where
        P: FnMut(&T) -> bool,
    {
        self.items.iter().position(predicate)
    }

    /// Change the active layer index if `idx < self.len()`.
    pub fn select(&mut self, idx: usize) -> bool {
        if idx >= self.items.len() {
            return false;
        }
        self.active_index = idx;
        true
    }

    /// Insert a new layer immediately above the active layer and make it active.
    pub fn insert_above_active(&mut self, item: T) -> usize {
        let insert_idx = (self.active_index + 1).min(self.items.len());
        self.items.insert(insert_idx, item);
        self.active_index = insert_idx;
        insert_idx
    }

    /// Insert a layer at `idx` (clamped to `0..=self.len()`), optionally selecting it as active.
    pub fn insert_at(&mut self, idx: usize, item: T, make_active: bool) -> usize {
        let insert_idx = idx.min(self.items.len());
        self.items.insert(insert_idx, item);
        if make_active {
            self.active_index = insert_idx;
        } else if insert_idx <= self.active_index {
            self.active_index += 1;
        }
        insert_idx
    }

    /// Remove the layer at `idx`, returning `None` if `self.len() <= 1` or `idx >= self.len()`.
    ///
    /// Keeps `active_index` pointing to the same remaining layer (or clamps to the new top
    /// layer if the active top layer was removed).
    pub fn remove(&mut self, idx: usize) -> Option<T> {
        if self.items.len() <= 1 || idx >= self.items.len() {
            return None;
        }
        let removed = self.items.remove(idx);
        if self.active_index >= self.items.len() {
            self.active_index = self.items.len() - 1;
        } else if idx < self.active_index {
            self.active_index -= 1;
        }
        Some(removed)
    }

    /// Move layer from `from` to `to`, keeping the currently active layer active.
    pub fn move_item(&mut self, from: usize, to: usize) -> bool {
        if from >= self.items.len() || to >= self.items.len() || from == to {
            return false;
        }
        let item = self.items.remove(from);
        self.items.insert(to, item);
        if self.active_index == from {
            self.active_index = to;
        } else if from < self.active_index && self.active_index <= to {
            self.active_index -= 1;
        } else if to <= self.active_index && self.active_index < from {
            self.active_index += 1;
        }
        true
    }

    /// Borrow `(&mut lower, &upper)` for adjacent layers `(upper_idx - 1, upper_idx)` (used by merge down).
    pub fn split_adjacent_pair_mut(&mut self, upper_idx: usize) -> Option<(&mut T, &T)> {
        if upper_idx == 0 || upper_idx >= self.items.len() {
            return None;
        }
        let (left, right) = self.items.split_at_mut(upper_idx);
        Some((&mut left[upper_idx - 1], &right[0]))
    }

    /// Atomically replace this stack with a freshly constructed valid [`LayerStack`].
    pub fn replace(&mut self, new_stack: Self) -> Self {
        std::mem::replace(self, new_stack)
    }

    /// Reconcile the stack order and membership against `targets`, reusing existing elements
    /// matched by key without ever allowing an empty stack.
    ///
    /// All missing items are created BEFORE existing items are reordered so `self` remains
    /// valid even if `targets` is empty.
    pub fn reconcile_by_key<K, Target, FKey, FTargetKey, FUpdate, FCreate>(
        &mut self,
        targets: &[Target],
        new_active_index: usize,
        mut item_key: FKey,
        mut target_key: FTargetKey,
        mut update_existing: FUpdate,
        mut create_missing: FCreate,
    ) -> Result<(), LayerStackError>
    where
        K: Eq + Hash,
        FKey: FnMut(&T) -> K,
        FTargetKey: FnMut(&Target) -> K,
        FUpdate: FnMut(&mut T, &Target),
        FCreate: FnMut(&Target) -> T,
    {
        if targets.is_empty() {
            return Err(LayerStackError::Empty);
        }

        // Pre-compute keys present in `self.items` and create all missing entries upfront
        // before mutating `self.items`.
        let mut present_keys = std::collections::HashSet::with_capacity(self.items.len());
        for item in &self.items {
            present_keys.insert(item_key(item));
        }

        let mut created: Vec<Option<T>> = Vec::with_capacity(targets.len());
        for target in targets {
            let k = target_key(target);
            if present_keys.remove(&k) {
                created.push(None);
            } else {
                created.push(Some(create_missing(target)));
            }
        }

        let mut existing: HashMap<K, T> = self
            .items
            .drain(..)
            .map(|item| {
                let k = item_key(&item);
                (k, item)
            })
            .collect();

        let mut rebuilt = Vec::with_capacity(targets.len());
        for (target, fresh_opt) in targets.iter().zip(created) {
            let mut item = match fresh_opt {
                Some(fresh) => fresh,
                None => {
                    let k = target_key(target);
                    existing
                        .remove(&k)
                        .unwrap_or_else(|| create_missing(target))
                }
            };
            update_existing(&mut item, target);
            rebuilt.push(item);
        }

        self.items = rebuilt;
        self.active_index = new_active_index.min(self.items.len() - 1);
        Ok(())
    }
}

impl<T> Index<usize> for LayerStack<T> {
    type Output = T;

    #[inline]
    fn index(&self, index: usize) -> &Self::Output {
        &self.items[index]
    }
}

impl<T> IndexMut<usize> for LayerStack<T> {
    #[inline]
    fn index_mut(&mut self, index: usize) -> &mut Self::Output {
        &mut self.items[index]
    }
}

impl<'a, T> IntoIterator for &'a LayerStack<T> {
    type Item = &'a T;
    type IntoIter = std::slice::Iter<'a, T>;

    #[inline]
    fn into_iter(self) -> Self::IntoIter {
        self.items.iter()
    }
}

impl<'a, T> IntoIterator for &'a mut LayerStack<T> {
    type Item = &'a mut T;
    type IntoIter = std::slice::IterMut<'a, T>;

    #[inline]
    fn into_iter(self) -> Self::IntoIter {
        self.items.iter_mut()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Clone, Debug, PartialEq, Eq)]
    struct DummyLayer {
        id: u64,
        name: String,
    }

    fn layer(id: u64, name: &str) -> DummyLayer {
        DummyLayer {
            id,
            name: name.to_string(),
        }
    }

    #[test]
    fn constructors_enforce_non_empty_and_active_bounds() {
        assert_eq!(
            LayerStack::<DummyLayer>::try_from_vec(vec![], 0),
            Err(LayerStackError::Empty)
        );
        assert_eq!(
            LayerStack::try_from_vec(vec![layer(1, "A")], 1),
            Err(LayerStackError::ActiveIndexOutOfBounds {
                active_index: 1,
                len: 1
            })
        );

        let stack = LayerStack::new(layer(1, "Base"));
        assert_eq!(stack.len(), 1);
        assert!(!stack.is_empty());
        assert_eq!(stack.active_index(), 0);
        assert_eq!(stack.active().id, 1);
        assert!(stack.below_active().is_empty());
        assert!(stack.above_active().is_empty());

        let stack2 = LayerStack::try_from_vec(vec![layer(1, "A"), layer(2, "B")], 1)
            .expect("valid 2-layer stack");
        assert_eq!(stack2.active_index(), 1);
        assert_eq!(stack2.active().id, 2);
        assert_eq!(stack2.below_active().len(), 1);
        assert_eq!(stack2.above_active().len(), 0);
    }

    #[test]
    fn remove_never_empties_stack_and_tracks_active_index() {
        let mut stack = LayerStack::new(layer(1, "L1"));
        assert_eq!(stack.remove(0), None, "cannot delete last remaining layer");
        assert_eq!(stack.len(), 1);
        assert_eq!(stack.active().id, 1);

        assert_eq!(stack.insert_above_active(layer(2, "L2")), 1);
        assert_eq!(stack.insert_above_active(layer(3, "L3")), 2);
        assert_eq!(stack.active_index(), 2);
        assert_eq!(stack.active().id, 3);

        // Removing a layer below active shifts active_index down by 1, preserving active item L3.
        let removed = stack.remove(0).expect("remove bottom");
        assert_eq!(removed.id, 1);
        assert_eq!(stack.len(), 2);
        assert_eq!(stack.active_index(), 1);
        assert_eq!(stack.active().id, 3);

        // Removing the active top layer clamps active_index to new top (L2).
        let removed_top = stack.remove(1).expect("remove active top");
        assert_eq!(removed_top.id, 3);
        assert_eq!(stack.len(), 1);
        assert_eq!(stack.active_index(), 0);
        assert_eq!(stack.active().id, 2);

        // Removing out-of-bounds or last remaining layer returns None.
        assert_eq!(stack.remove(99), None);
        assert_eq!(stack.remove(0), None);
        assert_eq!(stack.len(), 1);
    }

    #[test]
    fn move_item_preserves_active_layer_across_all_directions() {
        let mut stack = LayerStack::try_from_vec(
            vec![
                layer(10, "A"),
                layer(20, "B"),
                layer(30, "C"),
                layer(40, "D"),
            ],
            1,
        )
        .unwrap();
        assert_eq!(stack.active().id, 20);

        // Move active layer upward (1 -> 3).
        assert!(stack.move_item(1, 3));
        assert_eq!(stack.active_index(), 3);
        assert_eq!(stack.active().id, 20);

        // Move active layer downward (3 -> 1).
        assert!(stack.move_item(3, 1));
        assert_eq!(stack.active_index(), 1);
        assert_eq!(stack.active().id, 20);

        // Move layer below active above active (0 -> 2): active B shifts left to 0.
        assert!(stack.move_item(0, 2));
        assert_eq!(stack.active_index(), 0);
        assert_eq!(stack.active().id, 20);

        // Move layer above active below active (2 -> 0): active B shifts right to 1.
        assert!(stack.move_item(2, 0));
        assert_eq!(stack.active_index(), 1);
        assert_eq!(stack.active().id, 20);

        // No-op & out-of-bounds moves return false without mutating.
        assert!(!stack.move_item(1, 1));
        assert!(!stack.move_item(0, 99));
        assert_eq!(stack.active().id, 20);
    }

    #[test]
    fn reconcile_by_key_reuses_existing_and_rejects_empty_targets() {
        let mut stack = LayerStack::try_from_vec(
            vec![layer(1, "old1"), layer(2, "old2"), layer(3, "old3")],
            2,
        )
        .unwrap();

        let empty_targets: Vec<(u64, &str)> = vec![];
        assert_eq!(
            stack.reconcile_by_key(
                &empty_targets,
                0,
                |l| l.id,
                |t| t.0,
                |l, t| l.name = t.1.to_string(),
                |t| layer(t.0, t.1),
            ),
            Err(LayerStackError::Empty)
        );
        assert_eq!(stack.len(), 3, "failed reconcile must leave stack intact");

        let mut created_ids = Vec::new();
        let targets = vec![(3u64, "updated3"), (4u64, "fresh4"), (1u64, "updated1")];
        stack
            .reconcile_by_key(
                &targets,
                1,
                |l| l.id,
                |t| t.0,
                |l, t| l.name = t.1.to_string(),
                |t| {
                    created_ids.push(t.0);
                    layer(t.0, t.1)
                },
            )
            .expect("reconcile");
        assert_eq!(created_ids, vec![4]);
        assert_eq!(stack.len(), 3);
        assert_eq!(stack.active_index(), 1);
        assert_eq!(stack.active().id, 4);
        assert_eq!(stack[0], layer(3, "updated3"));
        assert_eq!(stack[1], layer(4, "fresh4"));
        assert_eq!(stack[2], layer(1, "updated1"));
    }

    #[test]
    fn insert_at_and_split_adjacent_pair_preserve_invariants() {
        let mut stack = LayerStack::new(layer(1, "Base"));
        assert_eq!(stack.insert_at(0, layer(0, "Under"), false), 0);
        assert_eq!(stack.active_index(), 1);
        assert_eq!(stack.active().id, 1);

        assert!(stack.split_adjacent_pair_mut(0).is_none());
        assert!(stack.split_adjacent_pair_mut(2).is_none());
        let (bottom, top) = stack.split_adjacent_pair_mut(1).expect("adjacent pair");
        assert_eq!(bottom.id, 0);
        assert_eq!(top.id, 1);
        bottom.name = "Merged".to_string();
        assert_eq!(stack[0].name, "Merged");
    }
}
