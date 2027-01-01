import { toRaw } from 'vue'

// When each answer was asked for, by its body and the lists in it. An answer
// can be old (the service worker keeps copies for offline), and changes.ts
// applies what you did since on top.
const askedTimes = new WeakMap<object, number>()

export function askedAt(answer: object): number {
  return askedTimes.get(toRaw(answer)) ?? 0
}

// Marks a value made from an answer as just as old.
export function dated<T extends object>(value: T, asked: number): T {
  askedTimes.set(toRaw(value), asked)
  return value
}
