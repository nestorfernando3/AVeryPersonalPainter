//! Mirror and radial symmetry applied to finished footprint dabs.
//!
//! Copies are generated after smoothing and resampling, so every branch of the symmetry has exactly
//! the same rhythm as the stroke under the stylus. Copies carry [`DAB_FLAG_MIRRORED`]: they deposit
//! from the shared brush reservoir but neither reset nor deplete it.

use crate::{FootprintDab, DAB_FLAG_MIRRORED, DAB_FLAG_STROKE_START};
use core::f32::consts::{PI, TAU};
use glam::Vec2;

pub const MIN_RADIAL_SEGMENTS: u32 = 2;
pub const MAX_RADIAL_SEGMENTS: u32 = 12;

/// Symmetry of the stroke around the centre of the sheet.
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub enum StrokeSymmetry {
    #[default]
    Off,
    /// Left/right mirror across the vertical axis.
    Vertical,
    /// Top/bottom mirror across the horizontal axis.
    Horizontal,
    /// Both axes: four branches.
    Quad,
    /// `n` rotated branches around the centre.
    Radial(u32),
}

impl StrokeSymmetry {
    /// Build from the C ABI pair. Unknown modes turn symmetry off.
    pub fn from_parts(mode: u32, segments: u32) -> Self {
        match mode {
            1 => Self::Vertical,
            2 => Self::Horizontal,
            3 => Self::Quad,
            4 => Self::Radial(segments.clamp(MIN_RADIAL_SEGMENTS, MAX_RADIAL_SEGMENTS)),
            _ => Self::Off,
        }
    }

    /// Insert the symmetric copies of `dabs[from..]` right after each original.
    pub fn expand(self, dabs: &mut Vec<FootprintDab>, from: usize, center: Vec2) {
        if self == Self::Off || from >= dabs.len() {
            return;
        }
        let originals = dabs.split_off(from);
        for dab in originals {
            dabs.push(dab);
            match self {
                Self::Off => {}
                Self::Vertical => dabs.push(mirrored(&dab, center, true, false)),
                Self::Horizontal => dabs.push(mirrored(&dab, center, false, true)),
                Self::Quad => {
                    dabs.push(mirrored(&dab, center, true, false));
                    dabs.push(mirrored(&dab, center, false, true));
                    dabs.push(mirrored(&dab, center, true, true));
                }
                Self::Radial(n) => {
                    for k in 1..n {
                        dabs.push(rotated(&dab, center, TAU * k as f32 / n as f32));
                    }
                }
            }
        }
    }
}

fn as_copy(dab: &FootprintDab) -> FootprintDab {
    let mut copy = *dab;
    copy.flags = (copy.flags & !DAB_FLAG_STROKE_START) | DAB_FLAG_MIRRORED;
    copy
}

fn mirrored(dab: &FootprintDab, center: Vec2, flip_x: bool, flip_y: bool) -> FootprintDab {
    let mut copy = as_copy(dab);
    if flip_x {
        copy.pos[0] = 2.0 * center.x - copy.pos[0];
        copy.vel[0] = -copy.vel[0];
        copy.angle_rad = PI - copy.angle_rad;
    }
    if flip_y {
        copy.pos[1] = 2.0 * center.y - copy.pos[1];
        copy.vel[1] = -copy.vel[1];
        copy.angle_rad = -copy.angle_rad;
    }
    copy
}

fn rotated(dab: &FootprintDab, center: Vec2, angle: f32) -> FootprintDab {
    let mut copy = as_copy(dab);
    let rot = Vec2::from_angle(angle);
    copy.pos = (center + rot.rotate(Vec2::from(dab.pos) - center)).to_array();
    copy.vel = rot.rotate(Vec2::from(dab.vel)).to_array();
    copy.angle_rad = dab.angle_rad + angle;
    copy
}

#[cfg(test)]
mod tests {
    use super::*;
    use bytemuck::Zeroable;

    fn dab(x: f32, y: f32) -> FootprintDab {
        FootprintDab {
            pos: [x, y],
            vel: [3.0, 1.0],
            angle_rad: 0.4,
            flags: DAB_FLAG_STROKE_START,
            ..FootprintDab::zeroed()
        }
    }

    #[test]
    fn copies_follow_their_original_and_never_restart_the_reservoir() {
        let center = Vec2::new(100.0, 100.0);
        let mut dabs = vec![dab(10.0, 10.0), dab(80.0, 60.0)];
        StrokeSymmetry::Quad.expand(&mut dabs, 1, center);
        assert_eq!(dabs.len(), 5, "dabs before `from` must stay untouched");
        assert_eq!(dabs[1].flags, DAB_FLAG_STROKE_START);
        let positions: Vec<_> = dabs[2..].iter().map(|d| d.pos).collect();
        assert_eq!(positions, [[120.0, 60.0], [80.0, 140.0], [120.0, 140.0]]);
        assert!(dabs[2..].iter().all(|d| d.flags == DAB_FLAG_MIRRORED));
        assert_eq!(dabs[2].vel, [-3.0, 1.0]);
        assert!((dabs[2].angle_rad - (PI - 0.4)).abs() < 1e-6);
    }

    #[test]
    fn radial_branches_keep_radius_and_even_spacing() {
        let center = Vec2::new(50.0, 50.0);
        let mut dabs = vec![dab(90.0, 50.0)];
        StrokeSymmetry::Radial(6).expand(&mut dabs, 0, center);
        assert_eq!(dabs.len(), 6);
        for (k, d) in dabs.iter().enumerate() {
            let expected = center + Vec2::from_angle(TAU * k as f32 / 6.0) * 40.0;
            assert!((Vec2::from(d.pos) - expected).length() < 1e-3);
        }
    }

    #[test]
    fn invalid_parts_are_safe() {
        assert_eq!(StrokeSymmetry::from_parts(99, 6), StrokeSymmetry::Off);
        assert_eq!(
            StrokeSymmetry::from_parts(4, 0),
            StrokeSymmetry::Radial(MIN_RADIAL_SEGMENTS)
        );
        assert_eq!(
            StrokeSymmetry::from_parts(4, u32::MAX),
            StrokeSymmetry::Radial(MAX_RADIAL_SEGMENTS)
        );
    }
}
