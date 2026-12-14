import './globals.css';
import type { Metadata, Viewport } from 'next';
import Header from '../components/Header';

export const metadata: Metadata = {
  title: { default: 'Arzea · Fondo de bikini', template: '%s · Arzea' },
  description: 'Valoraciones entre compañeros de equipo de voleibol: voto secreto, radar de 8 habilidades y evolución durante la temporada.',
};
export const viewport: Viewport = { width: 'device-width', initialScale: 1, viewportFit: 'cover', themeColor: '#f6f7f9' };

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="es">
      <body>
        <Header />
        <main>{children}</main>
      </body>
    </html>
  );
}
