import { LoginForm } from "./LoginForm";

export default async function LoginPage({ searchParams }: { searchParams: Promise<{ error?: string }> }) {
  const { error } = await searchParams;
  const notice =
    error === "no-profile"
      ? "Your login has no Studio 25 profile yet. Ask the owner to set up your access."
      : undefined;

  return (
    <main className="flex min-h-dvh items-center justify-center px-5">
      <div className="w-full max-w-sm">
        <div className="mb-8 text-center">
          <p className="brand-mark text-3xl font-semibold">STUDIO 25</p>
          <p className="mt-1 text-xs uppercase tracking-[0.3em] text-gold">AI Business OS</p>
          <p className="mt-3 text-sm text-charcoal/60">The intelligence behind beauty</p>
        </div>
        <div className="card p-6">
          <LoginForm notice={notice} />
        </div>
        <p className="mt-6 text-center text-xs text-charcoal/50">Demo environment · synthetic data only</p>
      </div>
    </main>
  );
}
