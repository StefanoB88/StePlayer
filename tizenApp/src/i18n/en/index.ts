// The whole English dictionary, in parts by area (one file per area keeps edits apart).
import { EN_CORE } from './core.ts';
import { EN_SHELL } from './shell.ts';
import { EN_SCREENS } from './screens.ts';
import { EN_PLAYER } from './player.ts';

export const ENGLISH_PARTS: { [italian: string]: string }[] = [EN_CORE, EN_SHELL, EN_SCREENS, EN_PLAYER];
