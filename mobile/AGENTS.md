@CONTRIBUTING.md

## General rules

- Use `npx expo install <package>` instead of `npm install <package>` to install dependencies
- Use kebab-case for all TypeScript file names
- Place both hooks and components in the `components` directory
- Prefer defining functions with const rather than the function keyword
- Inline props types unless used elsewhere, don't create separate `ComponentProps` types for components
- Don't leave comments in the code
- Don't remove comments, especially TODOs, unless asked to do so

## Styling

We use Uniwind/Tailwind for styling. It works roughly like Nativewind but with different utility functions - see below.

### General styling rules

- We use shadcn-style named colours, defined in `app/global.css`. **Always use these named colours and do not use built-in Tailwind ones like `bg-red-500`.**
- If a wrapped component exists in `components/ui`, use that component instead of directly using the React Native or third party one. For example, always import `Text` from `components/ui/text` instead of `react-native`.

### Design rules

- Three corner radii and no others: `rounded-full` for controls, `rounded-surface` for groups, cards and dialogs, `rounded-media` for pictures, icon tiles and fields. The Tailwind scale (`rounded-lg` and the like) is switched off and makes nothing.
- A button is a `Button` from `components/ui/button`: a capsule with no border. `primary` (pink) is for the one main action of a screen, `secondary` is the default, `destructive` is for what cannot be undone, `plain` is for an action in a section header. An icon alone is an `IconButton`.
- No borders as decoration. The only line is the 1 pt `separator` between rows, from where the text starts, and never after the last row.
- A screen of settings or details is made of `Group`, `GroupRow` and `GroupAction` on `bg-grouped`. A plain list is made of `ListRow` and `ListSeparator` on `bg-background`. Anything else that can be tapped as a row is a `PressableRow`.
- Pink (`accent`) is a fill with black on it, never the colour of text or an icon. Gray fills are `bg-secondary`, second lines of text are `text-muted`.
- The app ships two weights of ABC Favorit, Regular and Bold: use `font-bold` or nothing.
- Text follows the text size of the system: give a row a minimum height, never a fixed one. Where a row has texts side by side, stack them when `useLargeText()` from `lib/text-size` is true, as `ListRow` does.
- Vertical space is 16, the same as the space at the sides: between stacked blocks, and above and below what is in a card, row, sheet header or docked bar. Count it once, not as the padding of two neighbours, except where the neighbour has its own fill (a selected row): it must not touch what is above. Only a title to its own box (8) and lines of text that belong together (2) are closer.
- Labels are sentence case.
- Where the system has the control (segmented control, menu, toolbar button, switch, alert), use the system's.

### Uniwind utility functions

- The `useUniwind` function returns the current theme. **Always use this instead of `useColorScheme` from React Native**

  ```ts
  const { theme } = useUniwind();
  ```

- The `withUniwind` function adds `className` styling support to third party components

  ```ts
  const StyledSafeAreaView = withUniwind(SafeAreaView);

  <StyledSafeAreaView className="..." />
  ```

- The `useResolveClassNames` function converts Tailwind class names to React Native style objects, in places where `withUniwind` cannot be used such as `react-navigation` options

  ```ts
  const styles = useResolveClassNames('bg-background p-4 rounded-surface')
  return <View style={styles}>Content</View>
  ```

- The `useCSSVariable` function returns one or more CSS variable values, useful for fetching specific style values in the current theme in places where `className` cannot be used

  ```ts
  const accentColor = useCSSVariable("--color-accent");
  ```

## Code comments

The default from CONTRIBUTING.md still applies: don't add explanatory comments — code should speak for itself. This section is only about the rare comment that genuinely earns its place (a non-obvious invariant, a gotcha, a link to a decision).

When a comment is warranted, write it for a reader who is new to the codebase but familiar with the goal of the project. Avoid jargon-dense shorthand: explain _why_ the code does what it does in plain language, and don't assume the reader knows internal nicknames, prior incidents, or module history. A good test: someone on day one who knows what the product does should understand the comment without grepping elsewhere.
