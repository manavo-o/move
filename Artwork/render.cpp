// Orthographic studio render of a machined dumbbell. Offline asset generator only.
#include <cmath>
#include <algorithm>
#include <cstdio>
using namespace std;
struct V {
 double x,y,z;
 V operator+(V b)const{return {x+b.x,y+b.y,z+b.z};}
 V operator*(double k)const{return {x*k,y*k,z*k};}
 double dot(V b)const{return x*b.x+y*b.y+z*b.z;}
 V unit()const{return *this*(1/sqrt(dot(*this)));}
};
double box(double x,double y,double r){
 return min(max(x,y),0.)+hypot(max(x,0.),max(y,0.))-r;
}
double scene(V p,int* material=nullptr){
 double x=abs(p.x),r=hypot(p.y,p.z);
 double d=box(x-1.865,r-.126,.024);int m=0;
 for(int i=0;i<3;i++){
   double a=box(abs(x-(.92+i*.34))-.092,r-(.99-i*.082)-(-.073),.073);
   if(a<d){d=a;m=1;}
 }
 double b=box(abs(x-1.77)-.053,r-.22,.032);
 if(b<d){d=b;m=2;}
 if(material)*material=m;
 return d;
}
int main(){
 int n=1500;
 V eye={.54,.27,.797};eye=eye.unit();
 V right=V{eye.z,0,-eye.x}.unit(),up={-eye.y*right.z*-1,hypot(eye.x,eye.z),-eye.y*right.x};
 V light=V{-.38,.84,.45}.unit();
 for(int j=0;j<n;j++)for(int i=0;i<n;i++){
  double a=(i-n*.5)*4.35/n,b=(n*.5-j)*4.35/n;
  V p=right*(a*.866+b*.5)+up*(b*.866-a*.5)+eye*4;
  int m; bool hit=false;
  for(int k=0;k<100;k++){
   double d=scene(p,&m); if(d<.0001){hit=true;break;} if(d>8)break;
   p=p+eye*(-d);
  }
  if(!hit){fwrite("\0\0\0\0",1,4,stdout);continue;}
  double e=.0001,d=scene(p);
  V normal=V{scene(p+V{e,0,0})-d,scene(p+V{0,e,0})-d,scene(p+V{0,0,e})-d}.unit();
  double ao=1;
  for(double t:{.04,.13,.28,.5})ao-=.22*max(0.,1-scene(p+normal*t)/t);
  double spec=pow(max(0.,normal.dot((eye+light).unit())),20);
  double rim=pow(1-max(0.,normal.dot(eye)),3);
  double f=(.47+.53*normal.dot(light)+.17*normal.y)*ao;
  double grain=(rand()/double(RAND_MAX)-.5)*10;
  V c=V{255,74,24}*max(.16,f*1.5)+V{48,55,42}*(spec+rim)+V{0,54,28}*max(0.,f-.6);
  if(m!=1){
    double shine=.48+.31*sin(normal.y*9)+.18*cos(normal.y*18);
    if(abs(p.x)<.73)shine+=.1*sin(210*p.x+55*atan2(p.z,p.y))+.1*sin(210*p.x-55*atan2(p.z,p.y));
    c=V{245,238,231}*((m==2?.48:1.)*shine*ao+.3*spec);
  }
  for(double v:{c.x,c.y,c.z})putchar(clamp(int(v+grain),0,255));
  putchar(255);
 }
}
