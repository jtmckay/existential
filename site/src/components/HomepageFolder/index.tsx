import type { ReactNode } from 'react';
import Heading from '@theme/Heading';
import styles from './styles.module.css';

export default function HomepageFolder(): ReactNode {
  return (
    <section className={styles.folder}>
      <div className="container">
        <Heading as="h2" className={styles.title}>
          It's a folder of plain text
        </Heading>
        <p className={styles.lede}>
          Everything lives in one folder you work in: your notes, the routines you set up, and what
          the AI writes back for you. All of it is plain text you can open in any editor and still
          read in ten years, without Existential.
        </p>
        <p className={styles.lede}>
          When you rebuild your system, and you will, the last one's decisions are right there to
          build from. Nothing is locked inside an app you've moved on from.
        </p>
        <p className={styles.lede}>
          It's also what makes the AI useful. It forgets everything between conversations. The
          folder doesn't.
        </p>
      </div>
    </section>
  );
}
