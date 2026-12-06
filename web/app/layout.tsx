import type { Metadata } from "next";
import type { ReactNode } from "react";

export const metadata: Metadata = {
  title: "RealRail — BRL settlement on Arbitrum with USDG",
  description:
    "Brazilian merchants issue BRL invoices; buyers pay in Paxos USDG at the live Pyth USD/BRL rate. Arbitrum Open House São Paulo 2027.",
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body style={{ fontFamily: "system-ui, sans-serif", margin: 0, background: "#0b0f14", color: "#e8eef4" }}>
        {children}
      </body>
    </html>
  );
}
