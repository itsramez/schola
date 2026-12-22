/** Σ(pct × weight) / Σ(weight) — matches the teacher's Gradebook formula. Null when nothing is weighted. */
export function weightedAverage(items: { pct: number; weight: number }[]): number | null {
  const totalWeight = items.reduce((sum, i) => sum + i.weight, 0);
  if (totalWeight <= 0) return null;
  return items.reduce((sum, i) => sum + i.pct * i.weight, 0) / totalWeight;
}

/** The graded quizzes and exams that count toward an overall grade, as percent + weight pairs. */
export function weightedGradeItems(
  quizzes: { myAttempt?: { score: number; outOf: number }; myWeightPercent?: number; weightPercent?: number }[],
  tests: { myGrade?: { score: number; outOf: number }; myWeightPercent?: number; weightPercent?: number }[],
): { pct: number; weight: number }[] {
  return [
    ...quizzes
      .filter((q) => q.myAttempt && q.myAttempt.outOf > 0 && (q.myWeightPercent ?? q.weightPercent))
      .map((q) => ({ pct: (q.myAttempt!.score / q.myAttempt!.outOf) * 100, weight: (q.myWeightPercent ?? q.weightPercent)! })),
    ...tests
      .filter((t) => t.myGrade && t.myGrade.outOf > 0 && (t.myWeightPercent ?? t.weightPercent))
      .map((t) => ({ pct: (t.myGrade!.score / t.myGrade!.outOf) * 100, weight: (t.myWeightPercent ?? t.weightPercent)! })),
  ];
}
