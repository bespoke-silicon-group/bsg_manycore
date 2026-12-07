#define R restrict
float dot(const float *R a, const float *R b, int n){ float s=0; for(int i=0;i<n;i++) s+=a[i]*b[i]; return s; }
float sum(const float *R a, int n){ float s=0; for(int i=0;i<n;i++) s+=a[i]; return s; }
