const assert=require('node:assert/strict'),{evaluate}=require('../grade-policy.js');
const base={pages:100,notes:0,problems:100,marked:0,fold:0,wear:'none',stain:'none',damage:false};
const grade=x=>evaluate({...base,...x}).grade;
for(const [x,g] of [[{},'S'],[{notes:1},'A'],[{notes:5},'A'],[{notes:6},'B'],[{notes:20},'B'],[{notes:21},'reject'],[{fold:5},'A'],[{fold:6},'B'],[{fold:15},'B'],[{fold:16},'reject'],[{marked:1},'B'],[{marked:5},'B'],[{marked:6},'reject'],[{wear:'light'},'A'],[{wear:'visible'},'B'],[{stain:'light'},'B'],[{damage:true},'reject'],[{pages:0},null],[{problems:0,marked:0},'S'],[{problems:0,marked:1},null],[{pages:99,notes:5},'B'],[{problems:19,marked:1},'reject'],[{notes:101},null],[{fold:1.2},null]])assert.equal(grade(x),g,JSON.stringify(x));
console.log('PASS: objective grade boundaries, worst grade, rejection and invalid inputs');
