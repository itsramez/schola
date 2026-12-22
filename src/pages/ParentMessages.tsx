import { useState } from "react";
import { useSearchParams } from "react-router-dom";
import { Heart, MessageSquare } from "lucide-react";
import ChatOversight from "../components/messaging/ChatOversight";
import DirectMessages from "../components/messaging/DirectMessages";
import { useAppData } from "../store/AppDataContext";
import { useAuth } from "../store/AuthContext";
import { isSupabaseConfigured } from "../lib/supabaseClient";

type Tab = "teachers" | "child";

export default function ParentMessages() {
  const { riskSnapshots } = useAppData();
  const { profile } = useAuth();
  const [searchParams] = useSearchParams();
  const [tab, setTab] = useState<Tab>("teachers");
  const isReal = isSupabaseConfigured && profile?.role === "parent";

  if (!isReal) {
    // Demo mode has no parent accounts to message from — keep the read-only family view.
    return (
      <div className="flex flex-col h-[calc(100vh-8rem)] md:h-[calc(100vh-6rem)]">
        <header className="flex items-center gap-2 text-navy mb-1 shrink-0">
          <MessageSquare className="h-6 w-6" />
          <h1 className="text-2xl font-bold">Family Messages</h1>
        </header>
        <p className="text-slate-500 mb-4 shrink-0">A read-only view of Amara's class chats and teacher conversations.</p>
        <div className="flex-1 min-h-0">
          <ChatOversight viewerLabel="Parent" viewerIcon={Heart} />
        </div>
      </div>
    );
  }

  const childFirstName = riskSnapshots[0]?.studentName.split(" ")[0];
  const childs = childFirstName ? `${childFirstName}'s` : "your child's";

  return (
    <div className="flex flex-col h-[calc(100vh-8rem)] md:h-[calc(100vh-6rem)]">
      <header className="flex items-center gap-2 text-navy mb-1 shrink-0">
        <MessageSquare className="h-6 w-6" />
        <h1 className="text-2xl font-bold">Family Messages</h1>
      </header>
      <p className="text-slate-500 mb-4 shrink-0">
        Message {childs} teachers, or look over {childs} class chats and teacher conversations.
      </p>

      <div className="flex flex-wrap gap-2 mb-4 shrink-0">
        {(
          [
            { key: "teachers", label: "Teachers" },
            { key: "child", label: childFirstName ? `${childFirstName}'s chats` : "Child's chats" },
          ] as const
        ).map((t) => (
          <button
            key={t.key}
            onClick={() => setTab(t.key)}
            className={`rounded-full px-4 py-1.5 text-sm font-medium transition-colors ${
              tab === t.key
                ? "bg-navy text-white"
                : "bg-white text-slate-500 border border-slate-200 hover:border-navy/30"
            }`}
          >
            {t.label}
          </button>
        ))}
      </div>

      <div className="flex-1 min-h-0">
        {tab === "teachers" ? (
          <DirectMessages
            viewerRole="parent"
            initialOtherUserId={searchParams.get("teacher") ?? undefined}
            emptyText={`No teachers yet — they show up here once ${childFirstName ?? "your child"} is in a class.`}
          />
        ) : (
          <ChatOversight viewerLabel="Parent" viewerIcon={Heart} />
        )}
      </div>
    </div>
  );
}
