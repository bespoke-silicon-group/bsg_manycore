// Representative single-precision kernels (in the spirit of software/spmd FP tests)
#define R restrict
void saxpy(float *R a, float *R b, float *R c, float alpha, int n){ for(int i=0;i<n;i++) c[i]=alpha*a[i]+b[i]; }
float dot(const float *R a, const float *R b, int n){ float s=0; for(int i=0;i<n;i++) s+=a[i]*b[i]; return s; }
float l2norm2(const float *R a, int n){ float s=0; for(int i=0;i<n;i++) s+=a[i]*a[i]; return s; }
void matmul(const float *R A, const float *R B, float *R C, int M, int N, int P){
  for(int i=0;i<M;i++) for(int j=0;j<P;j++){ float s=0; for(int k=0;k<N;k++) s+=A[i*N+k]*B[k*P+j]; C[i*P+j]=s; } }
void conv1d(const float *R x, const float *R w, float *R y, int n, int k){
  for(int i=0;i<n-k+1;i++){ float s=0; for(int j=0;j<k;j++) s+=x[i+j]*w[j]; y[i]=s; } }
void conv3x3(const float *R in, const float *R w, float *R out, int H, int W){
  for(int y=1;y<H-1;y++) for(int x=1;x<W-1;x++){
    const float *p=in+(y-1)*W+(x-1);
    out[y*W+x]=p[0]*w[0]+p[1]*w[1]+p[2]*w[2]+p[W]*w[3]+p[W+1]*w[4]+p[W+2]*w[5]+p[2*W]*w[6]+p[2*W+1]*w[7]+p[2*W+2]*w[8]; } }
void jacobi(const float *R a, float *R b, int H, int W){
  for(int y=1;y<H-1;y++) for(int x=1;x<W-1;x++)
    b[y*W+x]=0.25f*(a[y*W+x-1]+a[y*W+x+1]+a[(y-1)*W+x]+a[(y+1)*W+x]); }
void fir(const float *R x, const float *R h, float *R y, int n, int taps){
  for(int i=taps;i<n;i++){ float acc=0; for(int t=0;t<taps;t++) acc+=h[t]*x[i-t]; y[i]=acc; } }
void fft_bfly(float *R re, float *R im, const float *R wr, const float *R wi, int half){
  for(int i=0;i<half;i++){ float tr=re[i+half]*wr[i]-im[i+half]*wi[i]; float ti=re[i+half]*wi[i]+im[i+half]*wr[i];
    re[i+half]=re[i]-tr; im[i+half]=im[i]-ti; re[i]+=tr; im[i]+=ti; } }
void nbody(const float *R px,const float *R py,const float *R pz,const float *R m,float *R ax,float *R ay,float *R az,int n){
  for(int i=0;i<n;i++){ float fx=0,fy=0,fz=0; for(int j=0;j<n;j++){ float dx=px[j]-px[i],dy=py[j]-py[i],dz=pz[j]-pz[i];
      float r2=dx*dx+dy*dy+dz*dz+1e-3f; float inv=m[j]/(r2*r2); fx+=dx*inv; fy+=dy*inv; fz+=dz*inv; } ax[i]=fx; ay[i]=fy; az[i]=fz; } }
int kmeans_assign(const float *R pt, const float *R cen, int k, int d){
  int best=0; float bd=1e30f; for(int c=0;c<k;c++){ float s=0; for(int j=0;j<d;j++){ float t=pt[j]-cen[c*d+j]; s+=t*t; } if(s<bd){bd=s;best=c;} } return best; }
float spmv_row(const float *R val, const int *R col, const float *R x, int nnz){ float s=0; for(int i=0;i<nnz;i++) s+=val[i]*x[col[i]]; return s; }
void horner(const float *R x, float *R y, int n){ for(int i=0;i<n;i++){ float t=x[i]; y[i]=((((0.1f*t+0.2f)*t+0.3f)*t+0.4f)*t+0.5f); } }
int mandel(float cr, float ci, int maxit){ float zr=0,zi=0; int i=0; for(;i<maxit;i++){ float zr2=zr*zr,zi2=zi*zi; if(zr2+zi2>4.0f) break; zi=2*zr*zi+ci; zr=zr2-zi2+cr; } return i; }
void relu_scale(float *R a, float s, int n){ for(int i=0;i<n;i++){ float t=a[i]*s; a[i]= t>0?t:0; } }
float maxpool(const float *R a, int n){ float m=a[0]; for(int i=1;i<n;i++) m = a[i]>m?a[i]:m; return m; }
void i2f_scale(const int *R a, float *R b, float s, int n){ for(int i=0;i<n;i++) b[i]=(float)a[i]*s; }
