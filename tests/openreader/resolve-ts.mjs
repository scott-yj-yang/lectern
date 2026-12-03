// Node resolve hook: OpenReader's TypeScript imports omit the ".ts" extension
// (it is bundled with esbuild); add it so Node's built-in type stripping can
// load the plugin's provider modules unchanged.
import { registerHooks } from 'node:module';

registerHooks({
  resolve(specifier, context, next) {
    if ((specifier.startsWith('./') || specifier.startsWith('../')) && !/\.[cm]?[jt]s$/.test(specifier)) {
      try {
        return next(specifier + '.ts', context);
      } catch {
        // fall through to the default resolution
      }
    }
    return next(specifier, context);
  },
});
