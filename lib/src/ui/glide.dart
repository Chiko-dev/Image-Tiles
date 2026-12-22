import 'dart:math' as math;

/// A number that eases towards its target and can be redirected mid-way
/// without a jump (a critically damped spring).
class Glide {
  Glide(this.value) : target = value;

  double value;
  double target;
  double _velocity = 0;

  void jump() {
    value = target;
    _velocity = 0;
  }

  void tick(double seconds, double stiffness) {
    final offset = value - target;
    final j = _velocity + stiffness * offset;
    final decay = math.exp(-stiffness * seconds);
    value = target + (offset + j * seconds) * decay;
    _velocity = (_velocity - stiffness * j * seconds) * decay;
  }

  bool settled(double tolerance) =>
      (value - target).abs() < tolerance && _velocity.abs() < tolerance * 10;
}
