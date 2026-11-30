import type { Metadata } from "next";

export const metadata: Metadata = {
  title: "Hurdl — vault dashboard",
  description: "Live dashboard for the Hurdl vault on Unichain Sepolia.",
};

export default function AppLayout({ children }: { children: React.ReactNode }) {
  return children;
}
