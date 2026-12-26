import {defineConfig} from 'vite';
export default defineConfig({base:'/app/customer/', publicDir:false,build:{rollupOptions:{input:'cloud.html'}}});
