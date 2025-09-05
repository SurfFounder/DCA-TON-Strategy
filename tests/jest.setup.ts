import '@ton-community/test-utils';

// Jest can't serialize BigInt by default → jest-worker crashes.
// Small polyfill to prevent logs/snapshots from failing tests.
(BigInt.prototype as any).toJSON = function () {
  return this.toString();
};
