import type { Metadata, Viewport } from "next";
import { Archivo } from "next/font/google";

const archivo = Archivo({ subsets: ["latin"], weight: ["400", "600", "800"], variable: "--font-archivo", display: "swap" });

export const metadata: Metadata = {
  title: "Hurdl — vault dashboard",
  description: "Live dashboard for the Hurdl vault on Unichain Sepolia.",
};
export const viewport: Viewport = { width: "device-width", initialScale: 1, themeColor: "#f3f2f2" };

export default function AppLayout({ children }: { children: React.ReactNode }) {
  return <div className={archivo.variable}>{children}</div>;
}
