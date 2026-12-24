// @openzim/libzim is installed only in qmd-library's image (its build stage), not in the
// helper container that type-checks the repo: its API is used untyped here.
declare module "@openzim/libzim";
