import { createElement } from "react";
import type { ReactNode } from "react";
import { Link } from "react-router-dom";
import { Award, ClipboardList, FileQuestion, MessageSquare, Target } from "lucide-react";
import type { LucideIcon } from "lucide-react";
import { useAppData } from "../store/AppDataContext";
import { useAuth } from "../store/AuthContext";
import { isSupabaseConfigured } from "../lib/supabaseClient";
import { parentProfile } from "../data/mockData";
import { getSubjectIcon } from "../subjectIcons";
import { daysUntil, formatFullDate, parseDate } from "../dateUtils";
import { weightedAverage, weightedGradeItems } from "../grades";
import type { Assignment, ExamKind, Quiz, TestEvent } from "../types";

const EXAM_KIND_LABEL: Record<ExamKind, string> = {
  quiz: "Quiz",
  midterm: "Midterm",
  final: "Final",
  exam: "Exam",
};

interface ClassGrades {
  key: string;
  subjectName: string;
  teacherName: string;
  /** Present in real mode — lets the parent message this teacher. */
  teacherId?: string;
  color: string;
  icon: string;
  assignments: Assignment[];
  quizzes: Quiz[];
  tests: TestEvent[];
}

/** A readable date, or null when there's none or it can't be read (e.g. a mistyped year). */
function dateLabel(iso?: string): string | null {
  if (!iso || Number.isNaN(parseDate(iso).getTime())) return null;
  return formatFullDate(iso);
}

function percent(score: number, outOf: number): number | null {
  return outOf > 0 ? (score / outOf) * 100 : null;
}

/** Every score this work has, as percents — graded homework, taken quizzes, graded exams. */
function gradedPercents(assignments: Assignment[], quizzes: Quiz[], tests: TestEvent[]): number[] {
  const values = [
    ...assignments.map((a) =>
      a.review?.status === "graded" && a.review.score !== undefined && a.review.outOf
        ? percent(a.review.score, a.review.outOf)
        : null,
    ),
    ...quizzes.map((q) => (q.myAttempt ? percent(q.myAttempt.score, q.myAttempt.outOf) : null)),
    ...tests.map((t) => (t.myGrade ? percent(t.myGrade.score, t.myGrade.outOf) : null)),
  ];
  return values.filter((v): v is number => v !== null);
}

function mean(values: number[]): number | null {
  return values.length === 0 ? null : values.reduce((sum, v) => sum + v, 0) / values.length;
}

export default function ParentGrades() {
  const { subjects, myEnrolledClasses, assignments, quizzes, tests, gradebookFeatureEnabled, riskSnapshots } =
    useAppData();
  const { profile } = useAuth();
  const isReal = isSupabaseConfigured && !!profile;
  const childName = isReal ? riskSnapshots[0]?.studentName ?? profile?.name ?? "" : parentProfile.studentName;
  const childFirstName = childName.split(" ")[0] || "your child";

  const styleFor = (subjectName: string) => {
    const matched = subjects.find((s) => s.name.toLowerCase() === subjectName.toLowerCase());
    return { color: matched?.color ?? "#2563EB", icon: matched?.icon ?? "BookOpen" };
  };

  // Real mode: one card per class the child is in. Demo mode has no classes, so it groups by subject.
  const groups: ClassGrades[] = isReal
    ? myEnrolledClasses.map((c) => ({
        key: c.id,
        subjectName: c.subjectName,
        teacherName: c.teacherName,
        teacherId: c.teacherId,
        ...styleFor(c.subjectName),
        assignments: assignments.filter((a) => a.classId === c.id),
        quizzes: quizzes.filter((q) => q.classId === c.id),
        tests: tests.filter((t) => t.classId === c.id),
      }))
    : subjects
        .map((s) => ({
          key: s.id,
          subjectName: s.name,
          teacherName: s.teacher,
          color: s.color,
          icon: s.icon,
          assignments: assignments.filter((a) => a.subjectId === s.id),
          quizzes: quizzes.filter((q) => q.subjectLabel.toLowerCase() === s.name.toLowerCase()),
          tests: tests.filter((t) => t.subjectId === s.id),
        }))
        .filter((g) => g.assignments.length + g.quizzes.length + g.tests.length > 0);

  // Anything that didn't land in a card above still belongs on the report.
  const placedAssignments = new Set(groups.flatMap((g) => g.assignments.map((a) => a.id)));
  const placedQuizzes = new Set(groups.flatMap((g) => g.quizzes.map((q) => q.id)));
  const placedTests = new Set(groups.flatMap((g) => g.tests.map((t) => t.id)));
  const other: ClassGrades = {
    key: "other",
    subjectName: "Other work",
    teacherName: "",
    color: "#64748B",
    icon: "BookOpen",
    assignments: assignments.filter((a) => !placedAssignments.has(a.id)),
    quizzes: quizzes.filter((q) => !placedQuizzes.has(q.id)),
    tests: tests.filter((t) => !placedTests.has(t.id)),
  };
  const cards = other.assignments.length + other.quizzes.length + other.tests.length > 0 ? [...groups, other] : groups;

  const overallWeighted = gradebookFeatureEnabled ? weightedAverage(weightedGradeItems(quizzes, tests)) : null;
  const overallAverage = mean(gradedPercents(assignments, quizzes, tests));
  const overall = overallWeighted ?? overallAverage;
  const quizzesTaken = quizzes.filter((q) => q.myAttempt).length;
  const examsGraded = tests.filter((t) => t.myGrade).length;
  const homeworkDone = assignments.filter((a) => a.status === "completed").length;

  return (
    <div className="space-y-8">
      <header>
        <div className="flex items-center gap-2 text-navy">
          <Award className="h-6 w-6" />
          <h1 className="text-2xl font-bold">Grades</h1>
        </div>
        <p className="text-slate-500 mt-1">Every grade {childFirstName} has received, class by class.</p>
      </header>

      <div className="grid grid-cols-2 md:grid-cols-4 gap-3 md:gap-4">
        <StatTile
          accent="bg-mint"
          value={overall === null ? "—" : `${Math.round(overall)}%`}
          label={overallWeighted !== null ? "Overall grade" : "Average score"}
        />
        <StatTile accent="bg-blue" value={`${quizzesTaken}/${quizzes.length}`} label="Quizzes taken" />
        <StatTile accent="bg-amber-500" value={`${examsGraded}/${tests.length}`} label="Exams graded" />
        <StatTile accent="bg-navy" value={`${homeworkDone}/${assignments.length}`} label="Homework done" />
      </div>
      {overallWeighted !== null && (
        <p className="-mt-5 text-xs text-slate-400">
          The overall grade counts quizzes and exams by the weight each teacher set — work with no weight doesn't
          count toward it. It's the same grade {childFirstName} sees.
        </p>
      )}

      {cards.length === 0 ? (
        <div className="rounded-xl border border-dashed border-slate-300 bg-white p-6 text-center text-sm text-slate-400">
          {childFirstName} isn't in any classes yet, so there are no grades to show.
        </div>
      ) : (
        <div className="space-y-4">
          {cards.map((g) => (
            <ClassCard key={g.key} group={g} gradebookFeatureEnabled={gradebookFeatureEnabled} />
          ))}
        </div>
      )}
    </div>
  );
}

function StatTile({ accent, value, label }: { accent: string; value: string; label: string }) {
  return (
    <div className="rounded-xl bg-white border border-slate-200 p-4">
      <div className={`h-1.5 w-8 rounded-full ${accent} mb-3`} />
      <p className="text-2xl font-bold text-navy">{value}</p>
      <p className="text-xs text-slate-500 mt-0.5">{label}</p>
    </div>
  );
}

function ClassCard({ group: g, gradebookFeatureEnabled }: { group: ClassGrades; gradebookFeatureEnabled: boolean }) {
  const weighted = gradebookFeatureEnabled ? weightedAverage(weightedGradeItems(g.quizzes, g.tests)) : null;
  const average = mean(gradedPercents(g.assignments, g.quizzes, g.tests));
  const grade = weighted ?? average;
  const isEmpty = g.assignments.length + g.quizzes.length + g.tests.length === 0;

  return (
    <section className="rounded-xl border border-slate-200 bg-white overflow-hidden">
      <div className="flex flex-wrap items-center gap-3 border-b border-slate-100 p-4">
        <div
          className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg"
          style={{ backgroundColor: `${g.color}1A`, color: g.color }}
        >
          {createElement(getSubjectIcon(g.icon), { className: "h-5 w-5" })}
        </div>
        <div className="min-w-0 flex-1">
          <p className="font-semibold text-slate-800 truncate">{g.subjectName}</p>
          {g.teacherName && <p className="text-xs text-slate-400 truncate">{g.teacherName}</p>}
        </div>
        <div className="text-right">
          <p className="text-lg font-bold text-navy leading-tight">{grade === null ? "—" : `${Math.round(grade)}%`}</p>
          <p className="text-[11px] text-slate-400">
            {weighted !== null ? "Weighted grade" : average !== null ? "Average" : "No grades yet"}
          </p>
        </div>
        {g.teacherId && (
          <Link
            to={`/messages?teacher=${g.teacherId}`}
            className="flex items-center gap-1.5 rounded-lg border border-slate-200 px-3 py-1.5 text-xs font-semibold text-slate-600 hover:border-blue/40 hover:text-blue"
          >
            <MessageSquare className="h-3.5 w-3.5" />
            Message
          </Link>
        )}
      </div>

      {isEmpty ? (
        <p className="px-4 py-3 text-sm text-slate-400">No homework, quizzes or exams in this class yet.</p>
      ) : (
        <div className="divide-y divide-slate-100">
          {g.assignments.length > 0 && (
            <ItemList title="Homework" icon={ClipboardList}>
              {g.assignments.map((a) => (
                <AssignmentRow key={a.id} assignment={a} />
              ))}
            </ItemList>
          )}
          {g.quizzes.length > 0 && (
            <ItemList title="Quizzes" icon={FileQuestion}>
              {g.quizzes.map((q) => (
                <Row
                  key={q.id}
                  title={q.title}
                  detail={dateLabel(q.dueDate) ? `Due ${dateLabel(q.dueDate)}` : undefined}
                  badge={
                    q.myAttempt ? (
                      <ScoreBadge score={q.myAttempt.score} outOf={q.myAttempt.outOf} />
                    ) : (
                      <StatusBadge text="Not taken" tone="slate" />
                    )
                  }
                />
              ))}
            </ItemList>
          )}
          {g.tests.length > 0 && (
            <ItemList title="Exams" icon={Target}>
              {g.tests.map((t) => (
                <Row
                  key={t.id}
                  title={t.title}
                  detail={[EXAM_KIND_LABEL[t.kind ?? "exam"], dateLabel(t.date)].filter(Boolean).join(" · ")}
                  badge={
                    t.myGrade ? (
                      <ScoreBadge score={t.myGrade.score} outOf={t.myGrade.outOf} />
                    ) : daysUntil(t.date) >= 0 ? (
                      <StatusBadge text="Upcoming" tone="blue" />
                    ) : (
                      <StatusBadge text="Not graded yet" tone="slate" />
                    )
                  }
                />
              ))}
            </ItemList>
          )}
        </div>
      )}
    </section>
  );
}

function ItemList({
  title,
  icon: Icon,
  children,
}: {
  title: string;
  icon: LucideIcon;
  children: ReactNode;
}) {
  return (
    <div className="px-4 py-3">
      <p className="flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wide text-slate-400 mb-1.5">
        <Icon className="h-3.5 w-3.5" />
        {title}
      </p>
      <div className="space-y-2">{children}</div>
    </div>
  );
}

function AssignmentRow({ assignment: a }: { assignment: Assignment }) {
  const due = dateLabel(a.dueDate);
  const review = a.review;
  let badge: ReactNode;
  if (review?.status === "graded") {
    badge =
      review.score !== undefined && review.outOf ? (
        <ScoreBadge score={review.score} outOf={review.outOf} />
      ) : (
        <StatusBadge text="Graded" tone="mint" />
      );
  } else if (review?.status === "resubmit") {
    badge = <StatusBadge text="Redo requested" tone="amber" />;
  } else if (a.status === "completed") {
    badge = <StatusBadge text={a.submissionEnabled ? "Turned in" : "Done"} tone="slate" />;
  } else if (daysUntil(a.dueDate) < 0) {
    badge = <StatusBadge text="Missing" tone="red" />;
  } else if (a.status === "in_progress") {
    badge = <StatusBadge text="In progress" tone="blue" />;
  } else {
    badge = <StatusBadge text="Not started" tone="slate" />;
  }
  return <Row title={a.title} detail={due ? `Due ${due}` : undefined} badge={badge} note={review?.feedback} />;
}

function Row({ title, detail, badge, note }: { title: string; detail?: string; badge: ReactNode; note?: string }) {
  return (
    <div>
      <div className="flex items-center justify-between gap-3">
        <div className="min-w-0">
          <p className="text-sm font-medium text-slate-800 truncate">{title}</p>
          {detail && <p className="text-xs text-slate-400">{detail}</p>}
        </div>
        {badge}
      </div>
      {note && <p className="text-xs text-slate-500 mt-1">Teacher's note: {note}</p>}
    </div>
  );
}

function ScoreBadge({ score, outOf }: { score: number; outOf: number }) {
  const p = percent(score, outOf) ?? 0;
  const tone = p >= 85 ? "bg-mint/10 text-mint" : p >= 60 ? "bg-blue/10 text-blue" : "bg-amber-50 text-amber-600";
  return (
    <span className={`shrink-0 rounded-full px-2.5 py-1 text-xs font-bold ${tone}`}>
      {score}/{outOf} · {Math.round(p)}%
    </span>
  );
}

const STATUS_TONES = {
  slate: "bg-slate-100 text-slate-500",
  blue: "bg-blue/10 text-blue",
  mint: "bg-mint/10 text-mint",
  amber: "bg-amber-50 text-amber-600",
  red: "bg-red-50 text-red-500",
} as const;

function StatusBadge({ text, tone }: { text: string; tone: keyof typeof STATUS_TONES }) {
  return (
    <span className={`shrink-0 rounded-full px-2.5 py-1 text-xs font-semibold ${STATUS_TONES[tone]}`}>{text}</span>
  );
}
