'use strict';

// 每个页面只登记自己的分区和数据。公共工作区负责切页、草稿与请求取消。
window.WhalePages = Object.create(null);
{
  const field = (path,label,kind,more={}) => ({path,label,kind,...more});
  const numeric = (path,label,min,max,unit='',step=1)=>field(path,label,'num',{min,max,unit,step});
  const toggle=(path,label)=>field(path,label,'bool');
  const prose=(path,label,maxLength,rows=4)=>field(path,label,'textarea',{maxLength,rows});
  window.WhaleFields = {field,numeric,toggle,prose};
}
